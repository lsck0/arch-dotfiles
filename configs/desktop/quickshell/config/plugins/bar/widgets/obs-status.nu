#!/usr/bin/env -S nu --no-config-file

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join ../../../scripts/lib/shell.nu) [dir-create xdg-path]

const CONFIG_RELATIVE = "obs-studio/plugin_config/obs-websocket/config.json"
const PORT_DEFAULT = 4455
const SUBSCRIPTIONS = 0b1001101
const EVENTS_REPOLL = [StreamState RecordState VirtualcamState ReplayBufferState CurrentProgramScene InputMuteStateChanged]
const EVENT_EXIT = "ExitStarted"
const MUTE_SOURCES = {Mic: "Mic/Aux", Desktop: "Desktop Audio", Game: "Game Audio"}
const APP_CAPTURE_KIND = "pipewire_audio_application_capture"
# a recording on the VirtualCam profile would take its capped 720p30 output, so it moves here and back
const PROFILE_RECORDING = "Recording"
const PROFILE_VIRTUALCAM = "VirtualCam"
# the profile to restore; a file, as a keybind's one-shot run starts the recording and the bar's run sees it stop
const RESTORE_RELATIVE = "quickshell/obs-profile-restore"
const EVENT_RECORD = "RecordStateChanged"
const OUTPUT_STOPPED = "OBS_WEBSOCKET_OUTPUT_STOPPED"
const COMMANDS = {
    toggleStream: [ToggleStream null]
    toggleRecord: [ToggleRecord null]
    toggleRecordPause: [ToggleRecordPause null]
    toggleReplay: [ToggleReplayBuffer null]
    saveReplay: [SaveReplayBuffer null]
    setScene: [SetCurrentProgramScene sceneName]
}
# the stream layout of creating/obs: its state is kept in obs, its pages take it as a browser event
const LAYOUT_COLLECTION = "Layout"
const LAYOUT_SLOT = {realm: OBS_WEBSOCKET_DATA_REALM_GLOBAL, slotName: dot-layout}
const LAYOUT_EMPTY = {timer: null, subject: "", channel: ""}
const LAYOUT_MINUTES_MAX = 600
const LAYOUT_SUBJECT_MAX = 80
const TWITCH_CHANNEL = '^[a-z0-9_]{0,25}$'
const MINUTE_MS = 60_000
const OP_HELLO = 0
const OP_IDENTIFY = 1
const OP_IDENTIFIED = 2
const OP_EVENT = 5
const OP_REQUEST = 6
const OP_REQUEST_BATCH = 8
const POLL_ACTIVE = 1sec
const POLL_IDLE = 5sec
const RECV_TIMEOUT = 6sec
const REQUEST_TIMEOUT = 5sec
const RECONNECT_MIN = 1sec
const RECONNECT_MAX = 5sec
const RECONNECT_GROWTH = 1.6
const ERROR_LENGTH_MAX = 120
const MAIN_JOB = 0
const TAG_SOCKET = 1
const TAG_EVENT = 2
const TAG_STDIN = 3
const ERROR_CLOSED = "connection closed"
const ERROR_EXITING = "obs exiting"
# general, scenes, inputs and outputs: without the last a stopped recording never gives its profile back
const SUBSCRIPTION_OUTPUTS = 0b1000000
# from this bit on obs sends its high volume events, one per frame
const SUBSCRIPTION_HIGH_VOLUME = 0x10000
const SHA256_BASE64_LENGTH = 44
const REQUEST_NAME = '^[A-Z][A-Za-z]+$'

export def config-read []: nothing -> any {
    let path = xdg-path config $CONFIG_RELATIVE
    let config = try { open $path } catch { return null }
    if $config.server_enabled? != true { return null }
    {port: ($config.server_port? | default $PORT_DEFAULT), password: ($config.server_password? | default "")}
}

def sha256-base64 []: string -> string {
    let digest = $in | hash sha256 --binary | encode base64
    assert (($digest | str length) == $SHA256_BASE64_LENGTH) $"sha256-base64: ($digest | str length) characters"
    $digest
}

def socket-recv []: nothing -> record {
    let message = try { job recv --tag $TAG_SOCKET --timeout $RECV_TIMEOUT } catch { error make {msg: "obs-websocket timed out"} }
    if $message.op == null { error make {msg: $ERROR_CLOSED} }
    assert ($message.op != $OP_EVENT) "socket-recv: an event under the replies' tag"
    $message
}

def socket-send [socket: int, message: record]: nothing -> nothing {
    assert ($socket != $MAIN_JOB) "socket-send: the main job is no socket, it would read its own message"
    assert ($message.op in [$OP_IDENTIFY $OP_REQUEST $OP_REQUEST_BATCH]) $"socket-send: op ($message.op) is obs's to send"
    $message | to json -r | job send $socket
}

# What obs answers to the message sent under this id, null when nothing came in time.
def reply-recv [id: string]: nothing -> any {
    assert ($id | is-not-empty) "reply-recv: without an id every reply matches"
    let deadline = (date now) + $REQUEST_TIMEOUT

    loop {
        let remaining = $deadline - (date now)
        if $remaining <= 0sec { return null }
        let reply = try { job recv --tag $TAG_SOCKET --timeout $remaining } catch { return null }
        if $reply.op == null { error make {msg: $ERROR_CLOSED} }
        if $reply.d.requestId? == $id { return $reply.d }
    }
}

# A request's or batch result's data, null when obs refused it or left it out.
def response-data []: any -> any {
    let result = $in
    if $result != null and $result.requestStatus.result { $result.responseData? | default {} }
}

export def request [socket: int, type: string, data: record = {}]: nothing -> any {
    assert ($type =~ $REQUEST_NAME) $"request: no obs request is called ($type)"
    let id = random uuid
    socket-send $socket {op: $OP_REQUEST, d: {requestType: $type, requestId: $id, requestData: $data}}
    reply-recv $id | response-data
}

# Many requests in one round trip: {key: {type, data}} answers {key: data}, null for a refused or unanswered one.
def requests-batch [socket: int, requests: record]: nothing -> record {
    assert ($requests | is-not-empty) "requests-batch: nothing asked"
    let unknown = $requests | values | get type | where $it !~ $REQUEST_NAME
    assert ($unknown | is-empty) $"requests-batch: no obs request is called ($unknown | to nuon)"
    let id = random uuid
    let asked = $requests | items {|key, r| {requestType: $r.type, requestId: $key, requestData: ($r.data? | default {})} }
    socket-send $socket {op: $OP_REQUEST_BATCH, d: {requestId: $id, haltOnFailure: false, requests: $asked}}
    let results = reply-recv $id | get -o results | default []

    let answers = $requests | columns | reduce --fold {} {|key, answers|
        $answers | insert $key ($results | where requestId? == $key | get 0? | response-data)
    }
    assert (($answers | columns) == ($requests | columns)) $"requests-batch: answers for ($answers | columns | to nuon)"
    $answers
}

# Binding 127.0.0.1:<port> fails while obs listens there: a probe that forks nothing and spawns no websocat.
def port-listening [port: int]: nothing -> bool { try { port $port $port | ignore; false } catch { true } }

export def socket-open [port: int]: nothing -> int {
    # a reply or close left over from the previous session would be read as this one's
    while (try { job recv --tag $TAG_SOCKET --timeout 0sec; true } catch { false }) { }
    let socket = job spawn {
        try {
            # null ends the stream: the thread feeding websocat's stdin outlives websocat, blocked in job recv
            generate {|_| let message = job recv; if $message == null { {} } else { {out: $message, next: 0} } } 0
            | to text
            | ^websocat --text --exit-on-eof $"ws://127.0.0.1:($port)" e> /dev/null
            | lines | each {|line|
                let message = $line | from json
                $message | job send --tag (if $message.op == $OP_EVENT { $TAG_EVENT } else { $TAG_SOCKET }) $MAIN_JOB
            } | ignore
        }
        try { null | job send (job id) }
        {op: null} | job send --tag $TAG_SOCKET $MAIN_JOB
    }
    assert ($socket != $MAIN_JOB) "socket-open: the feeder runs as the main job"
    $socket
}

# The feeder thread ends on the null; job kill alone leaves it blocked in job recv.
export def socket-close [socket: any]: nothing -> nothing {
    if $socket == null { return }
    assert ($socket != $MAIN_JOB) "socket-close: the main job is no socket"
    try { null | job send $socket }
    try { job kill $socket }
}

export def socket-identify [socket: int, password: string]: nothing -> nothing {
    let hello = socket-recv
    if $hello.op != $OP_HELLO { error make {msg: "unexpected greeting"} }
    let auth = $hello.d.authentication?
    let identify = {rpcVersion: ($hello.d.rpcVersion? | default 1), eventSubscriptions: $SUBSCRIPTIONS}
    let identify = if $auth == null { $identify } else {
        if ($password | is-empty) { error make {msg: "auth required but no password in config"} }
        let secret = $password + $auth.salt | sha256-base64
        $identify | insert authentication ($secret + $auth.challenge | sha256-base64)
    }
    assert (($identify.authentication? == null) == ($auth == null)) "socket-identify: the answer does not fit obs's challenge"
    socket-send $socket {op: $OP_IDENTIFY, d: $identify}
    # obs closes the socket on a failed auth instead of answering: past the hello that is a fault, not obs away
    let reply = try { socket-recv } catch {|e|
        error make {msg: (if $e.msg == $ERROR_CLOSED { "obs-websocket closed the connection at identify (wrong password?)" } else { $e.msg })}
    }

    if $reply.op != $OP_IDENTIFIED { error make {msg: "identify rejected"} }
}

# An identified socket, null while obs-websocket is disabled, away or refuses it.
export def obs-connect []: nothing -> any {
    let config = config-read
    if $config == null or not (port-listening $config.port) { return null }
    let socket = socket-open $config.port
    try { socket-identify $socket $config.password; $socket } catch { socket-close $socket; null }
}

def round-to [digits: int]: any -> float {
    let value = $in
    assert ($digits in 1..4) $"round-to: ($digits) digits"
    $value | default 0 | into float | math round --precision $digits
}

def timecode-seconds []: any -> int {
    let seconds = default "" | str replace -r '\..*' '' | split row ":" | where $it != "" | into int | reverse | enumerate
    | each {|part| $part.item * (60 ** $part.index) } | math sum
    assert ($seconds >= 0) $"timecode-seconds: ($seconds)"
    $seconds
}

def layout-stored []: any -> record {
    let stored = $in | get -o slotValue | default {}
    assert (($stored | describe) =~ '^record') $"layout-stored: ($stored | describe) in obs's slot"
    let state = $LAYOUT_EMPTY | merge $stored
    assert ($state.channel =~ $TWITCH_CHANNEL) $"layout-stored: ($state.channel) is no channel"
    $state
}

# The layout's state after a widget's command, null for one that changes nothing. A paused timer has no endMs.
export def layout-next [state: record, message: record, now_ms: int]: nothing -> any {
    assert (($state | columns | sort) == ($LAYOUT_EMPTY | columns | sort)) $"layout-next: a state of ($state | columns | to nuon)"
    assert ($now_ms > 0) $"layout-next: the clock says ($now_ms)"
    if $message.subject? != null {
        return ($state | update subject ($message.subject | into string | str trim | str substring --grapheme-clusters 0..<$LAYOUT_SUBJECT_MAX))
    }
    if $message.channel? != null {
        # a pasted address gives its last part
        let channel = $message.channel | into string | str trim | str trim --right --char "/" | split row "/" | last | str lowercase
        return (if $channel =~ $TWITCH_CHANNEL { $state | update channel $channel })
    }

    let minutes = try { $message.minutes | into int } catch { 0 }
    let timer = $state.timer
    if $message.timer? == start {
        if $minutes not-in 1..$LAYOUT_MINUTES_MAX { return null }
        let ms = $minutes * $MINUTE_MS
        return ($state | update timer {totalMs: $ms, leftMs: $ms, endMs: ($now_ms + $ms)})
    }
    if $timer == null { return null }

    let paused = $timer.endMs == null
    let left = [0 (if $paused { $timer.leftMs } else { $timer.endMs - $now_ms })] | math max
    match $message.timer? {
        pause => ($state | update timer ($timer | merge {leftMs: $left, endMs: (if $paused { $now_ms + $left })}))
        move => {
            let moved = [0 ($left + $minutes * $MINUTE_MS)] | math max
            let total = [$moved ($timer.totalMs + $minutes * $MINUTE_MS)] | math max
            $state | update timer {totalMs: $total, leftMs: $moved, endMs: (if not $paused { $now_ms + $moved })}
        }
        hide => ($state | update timer null)
        _ => null
    }
}

# Stores the state a command gives in obs and sends it to the pages.
def layout-apply [socket: int, message: record]: nothing -> nothing {
    let state = request $socket GetPersistentData $LAYOUT_SLOT | layout-stored
    let next = layout-next $state $message ((date now | into int) // 1_000_000)
    if $next == null {
        print --stderr $"obs-status: the layout takes no ($message | reject cmd | to nuon)"
        return
    }
    assert ($next.timer?.leftMs? | default 0 | $in >= 0) $"layout-apply: a timer below zero: ($next | to nuon)"

    assert ($next.channel =~ $TWITCH_CHANNEL) $"layout-apply: ($next.channel) is no channel"

    let event = {event_name: $LAYOUT_SLOT.slotName, event_data: {state: $next}}
    if (request $socket SetPersistentData ($LAYOUT_SLOT | insert slotValue $next)) == null {
        print --stderr "obs-status: SetPersistentData rejected, the layout keeps its state"
        return
    }
    if (request $socket CallVendorRequest {vendorName: "obs-browser", requestType: emit_event, requestData: $event}) == null {
        print --stderr "obs-status: obs-browser took no event, the layout's pages keep their state"
    }
}

# Two round trips: the inputs of the second are named by the first.
export def snapshot [socket: int]: nothing -> record {
    let got = requests-batch $socket {
        stats: {type: GetStats}
        stream: {type: GetStreamStatus}
        record: {type: GetRecordStatus}
        vcam: {type: GetVirtualCamStatus}
        replay: {type: GetReplayBufferStatus}
        scene: {type: GetCurrentProgramScene}
        scenes: {type: GetSceneList}
        profile: {type: GetProfileList}
        collection: {type: GetSceneCollectionList}
        layout: {type: GetPersistentData, data: $LAYOUT_SLOT}
        apps: {type: GetInputList, data: {inputKind: $APP_CAPTURE_KIND}}
    }
    let stats = $got.stats | default {}
    # an unanswered output status must not read as off air: the widgets would uncensor on stream
    let stream = $got.stream
    if $stream == null { error make {msg: "GetStreamStatus unanswered"} }
    let record = $got.record
    if $record == null { error make {msg: "GetRecordStatus unanswered"} }
    # null when the output does not exist (no v4l2loopback, replay buffer off): reads as off
    let vcam = $got.vcam | default {}
    let replay = $got.replay | default {}
    let scene = $got.scene | default {}
    let scenes = $got.scenes | default {}
    let profile = $got.profile | get -o currentProfileName | default ""
    let apps = $got.apps | get -o inputs | default []
        | each {|input| {label: $input.inputName, name: $input.inputName} }
    let sources = $MUTE_SOURCES | transpose label name | append $apps | uniq-by label | enumerate | flatten
    let fixed = $sources | first ($MUTE_SOURCES | columns | length) | get name
    assert ($fixed == ($MUTE_SOURCES | values)) $"snapshot: an app's capture replaced a mute source: ($fixed | to nuon)"
    let levels = requests-batch $socket ($sources | reduce --fold {} {|input, levels|
        let data = {inputName: $input.name}
        $levels | insert $"mute ($input.index)" {type: GetInputMute, data: $data}
            | insert $"volume ($input.index)" {type: GetInputVolume, data: $data}
    })
    let inputs = $sources | each {|input|
        let mute = $levels | get $"mute ($input.index)" | get -o inputMuted
        let volume = $levels | get $"volume ($input.index)" | get -o inputVolumeMul
        {label: $input.label, mute: $mute, volume: $volume}
    }
    let sent = $stream.outputTotalFrames? | default 0
    let skipped = $stream.outputSkippedFrames? | default 0
    {
        connected: true
        streaming: ($stream.outputActive? == true)
        streamReconnecting: ($stream.outputReconnecting? == true)
        recording: ($record.outputActive? == true)
        recordPaused: ($record.outputPaused? == true)
        virtualcam: ($vcam.outputActive? == true)
        replayBuffer: ($replay.outputActive? == true)
        streamSeconds: ($stream.outputTimecode? | timecode-seconds)
        recordSeconds: ($record.outputTimecode? | timecode-seconds)
        streamBytes: ($stream.outputBytes? | default 0)
        recordBytes: ($record.outputBytes? | default 0)
        congestion: ($stream.outputCongestion? | round-to 3)
        droppedFrames: $skipped
        dropPct: (if $sent > 0 { $skipped * 100.0 / $sent | round-to 2 } else { 0.0 })
        fps: ($stats.activeFps? | round-to 1)
        cpu: ($stats.cpuUsage? | round-to 1)
        freeDiskMb: ($stats.availableDiskSpace? | round-to 1)
        renderSkipped: ($stats.renderSkippedFrames? | default 0)
        renderTotal: ($stats.renderTotalFrames? | default 0)
        encoderSkipped: ($stats.outputSkippedFrames? | default 0)
        encoderTotal: ($stats.outputTotalFrames? | default 0)
        scene: ($scene.currentProgramSceneName? | default "")
        # obs lists scenes bottom first
        scenes: ($scenes.scenes? | default [] | reverse | get -o sceneName | compact --empty)
        # null on a collection without the layout's pages
        layout: (if $got.collection.currentSceneCollectionName? == $LAYOUT_COLLECTION { $got.layout | layout-stored })
        mutes: ($inputs | where mute != null | each {|i| [$i.label $i.mute] } | into record)
        volumes: ($inputs | where volume != null | each {|i| [$i.label ($i.volume | round-to 4)] } | into record)
    } | merge (if $record.outputActive? == true and $profile == $PROFILE_VIRTUALCAM {
        {error: $"recording on the ($PROFILE_VIRTUALCAM) profile's output"}
    } else { {} })
}

def command-apply [socket: int, line: string]: nothing -> bool {
    let message = try { $line | from json | into record } catch { return false }
    let cmd = $message.cmd? | default ""

    if $cmd in [toggleMute setInputVolume] {
        assert ($cmd not-in $COMMANDS) $"command-apply: ($cmd) is in COMMANDS too, that entry is never reached"
        let source = $message.source? | default ""
        if $source == "" { return false }
        let input = $MUTE_SOURCES | get -o $source | default $source

        if $cmd == toggleMute {
            if (request $socket ToggleInputMute {inputName: $input}) == null {
                print --stderr $"obs-status: ToggleInputMute\(($input)) rejected"
            }
            return true
        }

        let volume = try { $message.volume | into float } catch { return false }
        let volume = [([$volume 0.0] | math max) 1.0] | math min
        if (request $socket SetInputVolume {inputName: $input, inputVolumeMul: $volume}) == null {
            print --stderr $"obs-status: SetInputVolume\(($input)) rejected"
        }
        # the widget already moved its fader; a re-poll would fight a live drag
        return false
    }

    if $cmd == layout {
        layout-apply $socket $message
        return true
    }

    let entry = $COMMANDS | get -o $cmd
    if $entry == null { return false }
    assert (($entry | length) == 2) $"command-apply: ($cmd) maps to ($entry | to nuon), not a request and its field"
    if $cmd == toggleRecord { recording-profile $socket }
    let data = if $entry.1 == null { {} } else {
        if ($message.scene? | is-empty) { return false }
        {($entry.1): ($message.scene | into string)}
    }
    if (request $socket $entry.0 $data) == null { print --stderr $"obs-status: ($entry.0) rejected" }

    true
}

def restore-path []: nothing -> path {
    xdg-path state $RESTORE_RELATIVE
}

# Moves a VirtualCam recording to Recording first; obs refuses while an output runs, the snapshot carries that error.
def recording-profile [socket: int]: nothing -> nothing {
    assert ($PROFILE_RECORDING != $PROFILE_VIRTUALCAM) $"recording-profile: moves ($PROFILE_VIRTUALCAM) to itself"
    let record = request $socket GetRecordStatus | default {}
    if $record.outputActive? == true { return }
    let profile = request $socket GetProfileList | get -o currentProfileName | default ""
    if $profile != $PROFILE_VIRTUALCAM { return }

    if (request $socket SetCurrentProfile {profileName: $PROFILE_RECORDING}) == null {
        print --stderr $"obs-status: SetCurrentProfile\(($PROFILE_RECORDING)) rejected, recording on ($PROFILE_VIRTUALCAM)"
        return
    }

    let path = restore-path
    dir-create ($path | path dirname)

    $PROFILE_VIRTUALCAM | save -f $path
    assert ((open --raw $path) == $PROFILE_VIRTUALCAM) $"recording-profile: ($path) lost the profile to restore"
}

# Returns to the profile recording-profile left once no recording runs; a refused change keeps the file.
def profile-restore [socket: int]: nothing -> nothing {
    let path = restore-path
    let profile = try { open --raw $path | str trim } catch { return }
    let record = request $socket GetRecordStatus | default {}
    if $record.outputActive? == true { return }

    if (request $socket SetCurrentProfile {profileName: $profile}) == null {
        print --stderr $"obs-status: SetCurrentProfile\(($profile)) rejected, staying on ($PROFILE_RECORDING)"
        return
    }

    rm -f $path
}

def emit [payload: record, last: string]: nothing -> string {
    assert ("connected" in $payload) $"emit: a state without connected: ($payload | columns | to nuon)"
    let line = $payload | to json -r
    assert (not ($line | str contains "\n")) "emit: a state over several lines, the widget parses each on its own"
    if $line != $last { print $line }
    $line
}

def main [] {
    assert ($POLL_ACTIVE < $POLL_IDLE) $"obs-status: idle polls every ($POLL_IDLE), active every ($POLL_ACTIVE)"
    assert ($REQUEST_TIMEOUT < $RECV_TIMEOUT) $"obs-status: a request waits ($REQUEST_TIMEOUT), the handshake ($RECV_TIMEOUT)"
    assert ($RECONNECT_MIN <= $RECONNECT_MAX) $"obs-status: reconnects start at ($RECONNECT_MIN), past ($RECONNECT_MAX)"
    assert ($RECONNECT_GROWTH > 1) $"obs-status: a backoff growing by ($RECONNECT_GROWTH) never backs off"
    assert (($SUBSCRIPTIONS | bits and $SUBSCRIPTION_OUTPUTS) != 0) "obs-status: no output events, a profile is never restored"
    assert ($SUBSCRIPTIONS < $SUBSCRIPTION_HIGH_VOLUME) $"obs-status: subscribes to per frame events: ($SUBSCRIPTIONS)"
    let wakes = $EVENTS_REPOLL | any {|prefix| $EVENT_RECORD starts-with $prefix }
    assert $wakes $"obs-status: ($EVENT_RECORD) wakes nothing, a profile is never restored"
    let inputs = $MUTE_SOURCES | values
    assert (($inputs | uniq) == $inputs) $"obs-status: two faders on one input: ($inputs | to nuon)"
    let tags = [$TAG_SOCKET $TAG_EVENT $TAG_STDIN]
    assert (($tags | uniq) == $tags) $"obs-status: two kinds of message under one tag: ($tags | to nuon)"
    let fields = $COMMANDS | values | each { get 1 } | compact | uniq
    assert ($fields == [sceneName]) $"obs-status: command-apply only fills sceneName, COMMANDS wants ($fields | to nuon)"
    job spawn {
        ^cat | lines | each {|line| {stdin: $line} | job send --tag $TAG_STDIN $MAIN_JOB } | ignore
        {eof: true} | job send --tag $TAG_STDIN $MAIN_JOB
    }
    mut last = emit {connected: false} ""
    mut backoff = $RECONNECT_MIN

    loop {
        let config = config-read

        if $config == null {
            $last = emit {connected: false, error: "obs-websocket disabled"} $last
            sleep $RECONNECT_MAX
            continue
        }

        let socket = if (port-listening $config.port) { socket-open $config.port }
        let failure = try {
            if $socket == null { error make {msg: $ERROR_CLOSED} }
            socket-identify $socket $config.password
            $backoff = $RECONNECT_MIN
            # a recording that stopped while no run was connected, obs closing included
            profile-restore $socket
            mut due = true
            mut polled = date now
            mut active = false
            loop {
                let interval = if $active { $POLL_ACTIVE } else { $POLL_IDLE }
                if $due or (date now) - $polled >= $interval {
                    let state = snapshot $socket
                    $active = $state.streaming or $state.recording or $state.virtualcam or $state.replayBuffer
                    $last = emit $state $last
                    $polled = date now
                    $due = false
                }
                let message = try { job recv --timeout ($interval - ((date now) - $polled)) } catch { null }
                if $message == null { continue }
                if $message.eof? == true { exit 0 }
                if $message.stdin? != null {
                    $due = command-apply $socket $message.stdin
                } else if $message.op == null {
                    error make {msg: $ERROR_CLOSED}
                } else if $message.op == $OP_EVENT and $message.d.eventType == $EVENT_EXIT {
                    error make {msg: $ERROR_EXITING}
                } else if $message.op == $OP_EVENT and ($EVENTS_REPOLL | any {|prefix| $message.d.eventType | str starts-with $prefix }) {
                    if $message.d.eventType == $EVENT_RECORD and $message.d.eventData?.outputState? == $OUTPUT_STOPPED {
                        profile-restore $socket
                    }
                    $due = true
                }
            }
        } catch {|error| $error.msg }
        socket-close $socket
        # obs closing or not listening yet is no fault
        let state = if $failure in [$ERROR_CLOSED $ERROR_EXITING] { {connected: false} } else {
            {connected: false, error: ($failure | str substring 0..<$ERROR_LENGTH_MAX)}
        }
        $last = emit $state $last
        sleep $backoff
        $backoff = [$RECONNECT_MAX ($backoff * $RECONNECT_GROWTH)] | math min
        assert ($backoff >= $RECONNECT_MIN) $"obs-status: reconnecting every ($backoff)"
    }
}
