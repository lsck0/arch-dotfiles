use module.nu *
use ../../base/xdg/mod.nu [user-dir]
use ini.nu [ini-rows]

export const meta = {
    packages: {
        pacman: [
            lib32-obs-vkcapture obs-pipewire-audio-capture obs-plugin-waveform-bin obs-studio
            obs-vkcapture websocat xdg-user-dirs
            npm
        ]
    }
}

export const options = {
    vaapi_render_node: {
        type: string?
        default: null
        doc: "The /dev/dri render node the vaapi encoders use, by-path so it survives reboots"
        label: "VAAPI render node"
    }
    canvas: {
        type: string?
        default: null
        doc: "Canvas WxH: every profile's base and video output, and the Bare and VirtualCam collections"
    }
    mic: {
        type: string?
        default: null
        doc: "The pipewire source node the Mic/Aux of the Streaming and Bare collections captures"
        label: "Microphone"
    }
    webcam: {
        type: string?
        default: null
        doc: "The v4l2 device the VirtualCam collection's Camera captures, by-id so it survives replugging"
    }
    monitor_device: {
        type: string?
        default: null
        doc: "The pipewire sink node obs monitors audio on"
        label: "Monitoring device"
    }
    record_encoder: {
        type: string?
        default: null
        doc: "The recording encoder of the Recording and Streaming profiles"
        label: "Recording encoder"
        choices: [
            av1_ffmpeg_vaapi_tex hevc_ffmpeg_vaapi_tex ffmpeg_vaapi_tex obs_nvenc_av1_tex obs_nvenc_h264_tex obs_x264
        ]
    }
    stream_encoder: {
        type: string?
        default: null
        doc: "The streaming encoder; h264 is what every ingest takes"
        label: "Streaming encoder"
        choices: [ffmpeg_vaapi_tex obs_nvenc_h264_tex obs_x264]
    }
    # the virtual camera sends raw YUYV: 4k at 30 fps is ~500 MB/s that every consumer scales per frame
    virtualcam_height: {
        type: int
        default: 720
        doc: "Height cap of the virtual camera's output, scaled from the canvas"
        label: "Virtual camera height"
        min: 240
        max: 2160
    }
    stream_height: {
        type: int
        default: 1080
        doc: "Height cap of the stream's output, scaled from the canvas"
        label: "Stream height"
        min: 240
        max: 2160
    }
    mcp: {type: bool, default: true, doc: "Register obs-mcp with the coding agents; off, no agent session starts its server", label: "MCP server"}
}

const HERE = path self .
const WEBSOCKET_PORT = 4455
const WEBSOCKET_PASSWORD_LENGTH = 32
const CANVAS_FALLBACK = "1920x1080"
const PORTAL_TOKEN = "RestoreToken"
const SECRET_SCENES = "Streaming.json"
const STREAMING_COLLECTION = "Streaming.json"
const SECRET_SERVICE = "service.json"
# scene item keys obs derives from pos, scale and bounds on load
const ITEM_RELATIVE_KEYS = [pos_rel scale_rel scale_ref bounds_rel]
const GLOBAL = {General: {AutomaticSearch: "true", SafeMode: "false", ConfirmOnExit: "true"}}
# obs 31+ reads the selection here, else it opens an empty Untitled; FirstRun unset opens the setup wizard
const USER_GENERAL = {General: {FirstRun: "true"}}
const SELECT_STREAMING = {Profile: Streaming, ProfileDir: Streaming, SceneCollection: Streaming, SceneCollectionFile: $STREAMING_COLLECTION}
const SELECT_BARE = {Profile: Recording, ProfileDir: Recording, SceneCollection: Bare, SceneCollectionFile: Bare.json}
# obs never shows chromium's local network access prompt, so an https overlay could not reach discord's rpc
const LAUNCH_FLAGS = "--disable-features=LocalNetworkAccessChecks"

def vaapi-encodes [node: string, profile: string]: nothing -> bool {
    if (which vainfo | is-empty) { return false }
    ^vainfo --display drm --device $node | complete | get stdout | lines
    | any { $in =~ $'VAProfile($profile).*EncSlice' }
}

def --wrapped pactl-read [...args: string]: nothing -> oneof<string, nothing> {
    if (which pactl | is-empty) { return null }
    ^pactl ...$args | complete | if $in.exit_code == 0 { $in.stdout | str trim } else { null }
}

# The hardware node, never the default (it follows the bar's picker); external over built-in.
def audio-device [kind: string]: nothing -> oneof<string, nothing> {
    let nodes = pactl-read -f json list $kind
    if $nodes == null { return null }
    $nodes | from json | where properties."device.class"? == "sound"
    | sort-by {|n| $n.properties."device.bus"? == "pci" } name | get --optional 0.name
}

export def detect [cfg: record]: nothing -> record {
    let gpu = gpu-list | get --optional 0
    let monitor = monitors-live | sort-by {|m| -1 * $m.width * $m.height } name | get --optional 0
    let node = $cfg.vaapi_render_node | default $gpu.by_path?
    let nvidia = $gpu.vendor? == "nvidia"
    let vaapi = {|profile| $node != null and not $nvidia and (vaapi-encodes $node $profile) }
    let h264 = if (do $vaapi H264) { "ffmpeg_vaapi_tex" } else if $nvidia { "obs_nvenc_h264_tex" } else { "obs_x264" }

    {
        vaapi_render_node: $gpu.by_path?
        canvas: (if $monitor != null { $"($monitor.width)x($monitor.height)" } else { live-canvas })
        mic: (audio-device sources)
        webcam: (glob /dev/v4l/by-id/*-video-index0 | sort | get --optional 0)
        monitor_device: (audio-device sinks)
        record_encoder: (if (do $vaapi AV1) { "av1_ffmpeg_vaapi_tex" } else { $h264 })
        stream_encoder: $h264
    }
}

def obs-dir []: nothing -> path {
    xdg config obs-studio
}

# The canvas the live profiles have, for an apply outside the session, where no monitor answers.
def live-canvas []: nothing -> oneof<string, nothing> {
    let base = glob (obs-dir | path join basic profiles * basic.ini) | sort | each {|ini|
        let video = ini-rows (open --raw $ini) | where section == Video
        let cx = $video | where key == BaseCX | get --optional 0.value
        let cy = $video | where key == BaseCY | get --optional 0.value
        if $cx != null and $cy != null { $"($cx)x($cy)" }
    }
    $base | compact | get --optional 0
}

def canvas-size [cfg: record]: nothing -> record {
    $cfg.canvas | default $CANVAS_FALLBACK | parse "{w}x{h}" | get 0 | {w: ($in.w | into int), h: ($in.h | into int)}
}

def sink-name [node: string]: nothing -> string {
    pactl-read -f json list sinks | if $in == null { $node } else { from json | where name == $node | get --optional 0.description | default $node }
}

# The values of the profiles' @KEY@ placeholders: this user's dirs, the machine's devices and encoders.
def profile-values [cfg: record]: nothing -> record {
    let size = canvas-size $cfg
    let fit = {|cap| let h = [$cap $size.h] | math min; {w: (($h * $size.w / $size.h / 2 | math round) * 2), h: $h} }
    let virtualcam = do $fit $cfg.virtualcam_height
    let stream = do $fit $cfg.stream_height

    {
        HOME: $nu.home-dir
        XDG_VIDEOS: (user-dir VIDEOS)
        CANVAS_W: $size.w
        CANVAS_H: $size.h
        VIRTUALCAM_W: $virtualcam.w
        VIRTUALCAM_H: $virtualcam.h
        STREAM_RES: $"($stream.w)x($stream.h)"
        MONITOR_DEVICE: ($cfg.monitor_device | default default)
        MONITOR_NAME: (if $cfg.monitor_device == null { "Default" } else { sink-name $cfg.monitor_device })
        RECORD_ENCODER: $cfg.record_encoder
        STREAM_ENCODER: $cfg.stream_encoder
    }
}

def strip-token []: record -> record {
    update sources {
        each {|src|
            if ($src.settings? | describe) !~ "^record" { return $src }
            $src | update settings { reject --optional $PORTAL_TOKEN }
        }
    }
}

# Passes every scene item through edit with its relative copies dropped: obs derives them anew on load.
def scene-items [edit: closure]: record -> record {
    update sources {
        each {|src|
            if $src.id != "scene" { return $src }
            $src | update settings.items { each { do $edit $in | reject --optional ...$ITEM_RELATIVE_KEYS } }
        }
    }
}

# Rescales a collection laid out at another resolution to the canvas.
def scene-fit [size: record]: record -> record {
    let scene = $in
    let from = $scene.resolution
    if $from.x == $size.w and $from.y == $size.h { return $scene }
    let scale = {|v| {x: ($v.x * $size.w / $from.x), y: ($v.y * $size.h / $from.y)} }
    $scene | update resolution {x: $size.w, y: $size.h}
    | scene-items {|item| $item | update pos (do $scale $item.pos) | update bounds (do $scale $item.bounds) }
}

def scene-mic [mic: oneof<string, nothing>]: record -> record {
    if $mic == null or $in.AuxAudioDevice1? == null { return $in }
    $in | update AuxAudioDevice1.settings.device_id $mic
}

# A shared seed renders unmuted: a mute carried back into it would make machines without own copies record silence.
def scene-unmute [dir: path]: record -> record {
    let scene = $in
    if $dir != ($HERE | path join config scenes) { return $scene }
    $scene
    | if $in.AuxAudioDevice1? == null { $in } else { update AuxAudioDevice1 { upsert muted false } }
    | update sources { each {|src| if $src.muted? == true { $src | update muted false } else { $src } } }
}

def json-text []: record -> string { $"($in | to json --indent 2)\n" }

# A collection for this machine: its mic, with --machine also its canvas and webcam (the shared Streaming layout stays).
def scene-render [cfg: record, src: path, --machine]: nothing -> string {
    let scene = open $src | scene-mic $cfg.mic | scene-unmute ($src | path dirname)
    if not $machine { return ($scene | json-text) }

    $scene | scene-fit (canvas-size $cfg) | if $cfg.webcam == null { $in } else {
        update sources {
            each {|src| if $src.id == "v4l2_input" { $src | upsert settings.device_id $cfg.webcam } else { $src } }
        }
    } | json-text
}

# Keeps the live collection when it differs only in its portal token.
def scene-file [dest: path, text: string, mode: string]: nothing -> record {
    let live = if ($dest | path exists) { open --raw $dest } else { "" }
    let same = $live != "" and (($live | from json | strip-token) == ($text | from json | strip-token))
    file-text $dest (if $same { $live } else { $text }) --mode $mode
}

# Which repo collection a live one was last installed from, so backup can tell an edit obs has not loaded.
def applied-file [live: path]: nothing -> path {
    xdg state dotfiles obs $"($live | path basename).applied"
}

def scene-hash []: string -> string {
    from json | strip-token | to json --raw | hash sha256
}

# The encoder a profile's encoder json configures: the recording one, else the streaming one.
def json-encoder [cfg: record, file: path]: nothing -> oneof<string, nothing> {
    if ($file | path basename) == "recordEncoder.json" { $cfg.record_encoder } else { $cfg.stream_encoder }
}

# The repo keeps the vaapi quality keys (qp, CQP); x264 rates by crf and obs's own nvenc by cqp.
def encoder-native [encoder: oneof<string, nothing>]: record -> record {
    let json = $in
    if $json.qp? == null { return $json }
    match $encoder {
        "obs_x264" => {
            $json | rename --column {qp: crf}
            | if $in.rate_control? == "CQP" { update rate_control CRF } else { $in }
        }
        $e if ($e | default "" | str starts-with "obs_nvenc_") => ($json | rename --column {qp: cqp})
        _ => $json
    }
}

def encoder-repo [encoder: oneof<string, nothing>]: record -> record {
    let json = $in | reject --optional vaapi_device
    match $encoder {
        "obs_x264" if $json.crf? != null => {
            $json | rename --column {crf: qp}
            | if $in.rate_control? == "CRF" { update rate_control CQP } else { $in }
        }
        $e if ($e | default "" | str starts-with "obs_nvenc_") and $json.cqp? != null => {
            $json | rename --column {cqp: qp}
        }
        _ => $json
    }
}

def encoder-json [cfg: record, src: path]: nothing -> string {
    let json = open $src | encoder-native (json-encoder $cfg $src)
    let json = if $cfg.vaapi_render_node == null { $json } else { $json | upsert vaapi_device $cfg.vaapi_render_node }
    $json | json-text
}

def repo-scenes []: nothing -> list<path> {
    glob ($HERE | path join config scenes *.json) | sort
}

def repo-profiles []: nothing -> list<path> {
    glob ($HERE | path join config profiles * *)
}

def scene-seed [seed: path]: nothing -> path {
    host-seed ($seed | path dirname) ($seed | path basename)
}

export def link [cfg: record] {
    let obs = obs-dir
    let basic = $obs | path join basic
    let streaming = secret-path keys obs $SECRET_SCENES
    let service = secret-path keys obs $SECRET_SERVICE

    let scene = {|live, text, mode|
        [(scene-file $live $text $mode) (file-text (applied-file $live) ($text | scene-hash))]
    }
    let has_stream = secret-is-plaintext $streaming

    let selection = if $has_stream { $SELECT_STREAMING } else { $SELECT_BARE }

    let secret_scene = if $has_stream {
        (do $scene ($basic | path join scenes $STREAMING_COLLECTION) (scene-render $cfg $streaming) "600")
        | append (file-text ($basic | path join scenes $SECRET_SEED_MARKER) "")
    } else { [] }

    let scenes = $secret_scene ++ (repo-scenes | each {|seed|
        do $scene ($basic | path join scenes ($seed | path basename)) (scene-render $cfg (scene-seed $seed) --machine) "644"
    })
    # its pactl and user-dirs reads once, not per profile
    let values = profile-values $cfg

    let profiles = repo-profiles | each {|src|
        let dest = $basic | path join ($src | path relative-to ($HERE | path join config))
        if ($src | path basename) == "basic.ini" {
            file-render $src $dest $values
        } else {
            file-text $dest (encoder-json $cfg $src)
        }
    }
    let state = $scenes ++ $profiles | decls-flatten

    # obs saves its loaded collection and profile on exit, over anything written under it
    if (process-running obs) and ($state | any {|d| not ($d.target | path exists) or (open --raw $d.target) != $d.content }) {
        error make {msg: "obs runs, close it so its collections and profiles can be updated"}
    }

    let websocket = $obs | path join plugin_config obs-websocket config.json

    # the mcp only with the app it drives
    let mcp = if $cfg.mcp and (which obs npm | length) == 2 {
        [
            (mcp-npm obs-mcp ($HERE | path join config mcp) (xdg data obs-mcp))
            (mcp-command obs-mcp scripts/obs-mcp.nu --gate {probe: $"127.0.0.1:($WEBSOCKET_PORT)", app: OBS})
        ]
    }

    [
        $state
        (if (secret-is-plaintext $service) {
            file-copy $service ($basic | path join profiles Streaming service.json) --mode 600
        })
        (ini-merge ($obs | path join global.ini) $GLOBAL)
        (ini-merge ($obs | path join user.ini) ({Basic: $selection} | merge $USER_GENERAL) --missing-only)
        (step websocket-init $websocket --done=(websocket-ok $websocket))
        (step obs-private $obs --done=(obs-private-ok $obs))
        $mcp
        (desktop-override com.obsproject.Studio.desktop {
            $in | str replace --all --regex '(?m)^Exec=obs.*' $"Exec=obs ($LAUNCH_FLAGS)"
        })
    ]
}

# obs saves its files 0644 over the 600 dot gives the Streaming collection: a private dir keeps them unreadable to others.
def obs-private-ok [dir: path]: nothing -> bool {
    ($dir | path exists) and (ls --long --directory $dir | get 0.mode) == "rwx------"
}

export def obs-private [dir: path]: nothing -> nothing {
    mkdir $dir
    ^chmod 700 $dir
}

# The server settings dot holds obs-websocket to; obs writes its own config with the server off on a first start
const WEBSOCKET_SETTINGS = {
    alerts_enabled: false, auth_required: true, first_load: false, server_enabled: true, server_port: $WEBSOCKET_PORT
}

def websocket-read [file: path]: nothing -> record {
    try { open $file | into record } catch { {} }
}

# The config matches WEBSOCKET_SETTINGS and has a password; a running obs counts as ok, it rewrites the file on exit.
def websocket-ok [file: path]: nothing -> bool {
    if (process-running obs) { return true }
    let config = websocket-read $file
    ($config.server_password? | default "" | is-not-empty) and ($WEBSOCKET_SETTINGS | items {|k, v| ($config | get --optional $k) == $v } | all { $in })
}

# Brings the config to WEBSOCKET_SETTINGS, keeping its password; also fixes one obs wrote itself before this linked.
export def websocket-init [file: path]: nothing -> nothing {
    mkdir ($file | path dirname)
    let config = websocket-read $file
    let password = $config.server_password? | default "" | if ($in | is-empty) { random chars --length $WEBSOCKET_PASSWORD_LENGTH } else { $in }

    touch $file
    chmod 600 $file

    $config | merge $WEBSOCKET_SETTINGS | upsert server_password $password | to json --indent 4 | save --force $file
}

# Skips a collection obs has not loaded; drops a machine copy equal to its --seed render; never stores the portal token.
def scene-back [cfg: record, live: path, src: path, dest: path, --machine, --seed: path]: nothing -> nothing {
    if not ($live | path exists) { return }
    let applied = applied-file $live

    if ($applied | path exists) and (open --raw $applied) != (scene-render $cfg $src --machine=$machine | scene-hash) {
        log-warn $"($src) has edits obs has not loaded, kept it; close obs and dot apply --user creating/obs"
        return
    }

    let saved = open $live | strip-token

    let saved = if $machine or $saved.AuxAudioDevice1?.settings?.device_id? != $cfg.mic { $saved } else {
        $saved | scene-mic (open $src | get --optional AuxAudioDevice1.settings.device_id)
    }

    let unchanged = $seed != null and ($saved | scene-items {|item| $item }) == (
        scene-render $cfg $seed --machine | from json | strip-token | scene-items {|item| $item }
    )

    let next = if $unchanged { rm --force $dest; $seed } else {
        mkdir ($dest | path dirname)
        $saved | json-text | save --force $dest
        $dest
    }

    # next is the next link's source: record it as loaded, or the next backup takes its own write for a repo edit
    if ($applied | path exists) { scene-render $cfg $next --machine=$machine | scene-hash | save --force $applied }
}

# Writes a live profile back to the repo: placeholders stay, paths under this user's dirs become placeholders again.
def profile-back [live: path, repo: path]: nothing -> nothing {
    # videos first, it is under home
    let dirs = [[path placeholder]; [(user-dir VIDEOS) "@XDG_VIDEOS@"] [$nu.home-dir "@HOME@"]]
    let placeholders = ini-rows (open --raw $repo) | where {|r| $r.value != null and $r.value =~ '^@[A-Z_]+@$' }

    ini-rows (open --raw $live) | each {|l|
        let kept = $placeholders | where section == $l.section and key == $l.key | get --optional 0.value
        if $kept != null { return $"($l.key)=($kept)" }
        if $l.key == null or not ($l.key | str ends-with "Path") { return $l.line }
        let dir = $dirs | where {|d| $l.value == $d.path or ($l.value | str starts-with $"($d.path)/") } | get --optional 0
        $"($l.key)=(if $dir == null { $l.value } else { $l.value | str replace $dir.path $dir.placeholder })"
    } | to text | save --force $repo
}

export def backup [cfg: record]: nothing -> nothing {
    let basic = obs-dir | path join basic

    # only the Streaming collection and service.json are secrets: the rest backs up while they are locked or absent
    if (owner-unlocked) {
        let streaming = $basic | path join scenes $STREAMING_COLLECTION
        let streaming_secret = secret-path keys obs $SECRET_SCENES

        if ($streaming | path exists) { secret-seed-guard ($basic | path join scenes) $streaming_secret }
        scene-back $cfg $streaming $streaming_secret $streaming_secret
        let service = $basic | path join profiles Streaming service.json
        let service_secret = secret-path keys obs $SECRET_SERVICE

        if ($service | path exists) { cp --force $service $service_secret }

        # no backup.secrets, so no umask 077: a new file would be 644
        [$streaming_secret $service_secret] | where {|f| $f | path exists } | each {|f| ^chmod 600 $f } | ignore
    }

    for seed in (repo-scenes) {
        let own = host-file ($seed | path dirname) ($seed | path basename)
        scene-back $cfg ($basic | path join scenes ($seed | path basename)) (scene-seed $seed) $own --machine --seed $seed
    }

    let recorded = recorded-hashes

    for repo in (repo-profiles) {
        let live = $basic | path join ($repo | path relative-to ($HERE | path join config))
        let saved = ($live | path exists) and (open --raw $live | hash sha256) != ($recorded | get --optional $live)

        if not $saved { continue }

        if ($repo | path basename) == "basic.ini" {
            profile-back $live $repo
        } else {
            open $live | encoder-repo (json-encoder $cfg $repo) | json-text | save --force $repo
        }
    }
}
