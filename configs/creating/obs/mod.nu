use module.nu *
use std/assert
use ../../base/xdg/mod.nu [user-dir]
use ini.nu [ini-rows]
use ../../core/wallust/scripts/font.nu [font-load]
use ../../core/wallust/scripts/palette.nu [accent2-from app-roles dim-toward palette-rgb readable-on rgb-to-hex]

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
        doc: "The recording encoder of the Recording, Streaming and VirtualCam profiles"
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
    mcp: $MCP_OPTION
}

const HERE = path self .
const WEBSOCKET_PORT = 4455
const WEBSOCKET_PASSWORD_LENGTH = 32
# the server settings dot holds obs-websocket to; obs writes its own config with the server off on a first start
export const WEBSOCKET_SETTINGS = {
    alerts_enabled: false, auth_required: true, first_load: false, server_enabled: true, server_port: $WEBSOCKET_PORT
}
const CANVAS_FALLBACK = "1920x1080"
const PORTAL_TOKEN = "RestoreToken"
const SECRET_SCENES = "Streaming.json"
const STREAMING_COLLECTION = "Streaming.json"
const SECRET_SERVICE = "service.json"
# a local page's path in a repo collection, the layout's dir on the machine
const LAYOUT_PLACEHOLDER = "@LAYOUT@"
const LAYOUT_DIM_RATIO = 4.6
# scene item keys obs derives from pos, scale and bounds on load
export const ITEM_RELATIVE_KEYS = [pos_rel scale_rel scale_ref bounds_rel]
const GLOBAL = {General: {AutomaticSearch: "true", SafeMode: "false", ConfirmOnExit: "true"}}
# obs 31+ reads the selection here, else it opens an empty Untitled; FirstRun unset opens the setup wizard
const USER_GENERAL = {General: {FirstRun: "true"}}
const SELECT_STREAMING = {Profile: Streaming, ProfileDir: Streaming, SceneCollection: Streaming, SceneCollectionFile: $STREAMING_COLLECTION}
const SELECT_BARE = {Profile: Recording, ProfileDir: Recording, SceneCollection: Bare, SceneCollectionFile: Bare.json}
# obs never shows chromium's local network access prompt, so an https overlay could not reach discord's rpc
const LAUNCH_FLAGS = "--disable-features=LocalNetworkAccessChecks"
const CANVAS_SHAPE = '^[1-9]\d*x[1-9]\d*$'

def vaapi-encodes [node: string, profile: string]: nothing -> bool {
    assert ($profile in [H264 AV1]) $"obs: vainfo lists no profile family ($profile)"
    assert ($node | str starts-with "/dev/dri/") $"obs: ($node) is no render node"
    if not (command-exists vainfo) { return false }
    ^vainfo --display drm --device $node | complete | get stdout | lines
    | any { $in =~ $'VAProfile($profile).*EncSlice' }
}

def --wrapped pactl-read [...args: string]: nothing -> oneof<string, nothing> {
    # detect and plan run it: it may only ask
    assert ("list" in $args) $"obs: pactl ($args | str join ' ') could change the live audio"
    if not (command-exists pactl) { return null }
    ^pactl ...$args | complete | if $in.exit_code == 0 { $in.stdout | str trim } else { null }
}

# The hardware node, never the default (it follows the bar's picker); external over built-in.
def audio-device [kind: string]: nothing -> oneof<string, nothing> {
    assert ($kind in [sources sinks]) $"obs: pipewire has no ($kind) to capture or play on"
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

    let canvas = if $monitor != null { $"($monitor.width)x($monitor.height)" } else { live-canvas }
    let record = if (do $vaapi AV1) { "av1_ffmpeg_vaapi_tex" } else { $h264 }
    assert ($canvas == null or $canvas =~ $CANVAS_SHAPE) $"obs: detected the canvas ($canvas), wants WxH"
    assert ($h264 in $options.stream_encoder.choices) $"obs: detected ($h264), which stream_encoder does not offer"
    assert ($record in $options.record_encoder.choices) $"obs: detected ($record), which record_encoder does not offer"

    {
        vaapi_render_node: $gpu.by_path?
        canvas: $canvas
        mic: (audio-device sources)
        webcam: (glob /dev/v4l/by-id/*-video-index0 | sort | get --optional 0)
        monitor_device: (audio-device sinks)
        record_encoder: $record
        stream_encoder: $h264
    }
}

export def obs-dir []: nothing -> path { xdg config obs-studio }

def layout-dir []: nothing -> path { obs-dir | path join layout }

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

export def canvas-size [cfg: record]: nothing -> record {
    let canvas = $cfg.canvas | default $CANVAS_FALLBACK
    assert ($CANVAS_FALLBACK =~ $CANVAS_SHAPE) $"obs: the fallback canvas ($CANVAS_FALLBACK) is not WxH"
    if $canvas !~ $CANVAS_SHAPE { error make {msg: $"obs: canvas is ($canvas), wants WxH, like ($CANVAS_FALLBACK)"} }
    $canvas | parse "{w}x{h}" | get 0 | {w: ($in.w | into int), h: ($in.h | into int)}
}

def sink-name [node: string]: nothing -> string {
    assert ($node != "") "obs: a sink without a name, a null option means the default one"
    let name = pactl-read -f json list sinks
        | if $in == null { $node } else { from json | where name == $node | get --optional 0.description | default $node }
    # it lands in an ini line
    if ($name | lines | length) != 1 { error make {msg: $"obs: the sink ($node) has a name of several lines"} }
    $name
}

# The values of the profiles' @KEY@ placeholders: this user's dirs, the machine's devices and encoders.
export def profile-values [cfg: record]: nothing -> record {
    let size = canvas-size $cfg
    let fit = {|cap| let h = [$cap $size.h] | math min; {w: (($h * $size.w / $size.h / 2 | math round) * 2), h: $h} }
    let virtualcam = do $fit $cfg.virtualcam_height
    let stream = do $fit $cfg.stream_height
    assert ($virtualcam.h <= $size.h and $stream.h <= $size.h) $"obs: an output larger than the canvas ($size | to nuon)"
    assert ($virtualcam.w mod 2 == 0 and $stream.w mod 2 == 0) $"obs: an encoder takes no odd width: ($virtualcam.w), ($stream.w)"
    assert ($virtualcam.w > 0 and $stream.w > 0) $"obs: a canvas of ($size | to nuon) leaves no width"
    if null in [$cfg.record_encoder $cfg.stream_encoder] { error make {msg: "obs: no encoder set, dot plan creating/obs detects one"} }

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

export def strip-token []: record -> record {
    let scene = $in
    let bare = $scene | update sources { each {|src|
        if ($src.settings? | describe) !~ "^record" { return $src }
        $src | update settings { reject --optional $PORTAL_TOKEN }
    } }
    assert ($bare.sources | all { $in.settings?.RestoreToken? == null }) "obs: a portal token is left, it lets its holder capture the screen"
    assert (($bare | columns) == ($scene | columns)) "obs: a collection lost a key with its tokens"
    $bare
}

# Passes every scene item through edit with its relative copies dropped: obs derives them anew on load.
def scene-items [edit: closure]: record -> record {
    let collection = $in
    assert ("pos" not-in $ITEM_RELATIVE_KEYS) "obs: an item would lose its place, not a copy of it"
    let edited = $collection | update sources { each {|src|
        if $src.id != "scene" { return $src }
        $src | update settings.items { each { do $edit $in | reject --optional ...$ITEM_RELATIVE_KEYS } }
    } }
    let ids = {|c| $c.sources | where id == scene | each { $in.settings.items | get --optional id } }
    assert equal ($edited.sources | length) ($collection.sources | length) "obs: an edit of scene items lost a source"
    assert equal (do $ids $edited) (do $ids $collection) "obs: an edit of scene items lost one"
    $edited
}

# Rescales a collection laid out at another resolution to the canvas.
def scene-fit [size: record]: record -> record {
    let scene = $in
    let from = $scene.resolution
    if $from.x <= 0 or $from.y <= 0 { error make {msg: $"obs: a collection of ($from.x)x($from.y), nothing to scale from"} }
    if $from.x == $size.w and $from.y == $size.h { return $scene }
    let scale = {|v| {x: ($v.x * $size.w / $from.x), y: ($v.y * $size.h / $from.y)} }
    $scene | update resolution {x: $size.w, y: $size.h}
    | scene-items {|item| $item | update pos (do $scale $item.pos) | update bounds (do $scale $item.bounds) }
}

export def scene-mic [mic: oneof<string, nothing>]: record -> record {
    assert ($mic != "") "obs: an empty mic, null keeps the collection's own"
    if $mic == null or $in.AuxAudioDevice1? == null { return $in }
    $in | update AuxAudioDevice1.settings.device_id $mic
}

# A shared seed renders unmuted: a mute carried back into it would make machines without own copies record silence.
export def scene-unmute [dir: path]: record -> record {
    let scene = $in
    if $dir != ($HERE | path join config scenes) { return $scene }
    let open_mics = $scene
        | if $in.AuxAudioDevice1? == null { $in } else { update AuxAudioDevice1 { upsert muted false } }
        | update sources { each {|src| if $src.muted? == true { $src | update muted false } else { $src } } }
    let muted = $open_mics.sources | where { $in.muted? == true } | get --optional name
    assert ($muted | is-empty) $"obs: ($muted | str join ', ') stays muted, a machine without its own copy records silence"
    $open_mics
}

def json-text []: record -> string {
    let value = $in
    assert ($value | is-not-empty) "obs: an empty file, obs would replace it with its defaults"
    $"($value | to json --indent 2)\n"
}

# Swaps the dir from for to in the collection's local pages; a page of the canvas's own size does not scale its text up.
export def scene-pages [from: string, to: string, --size: record]: record -> record {
    assert ($from != $to) $"obs: the pages are in ($to) already"
    assert ($from != "") "obs: without a dir to replace every page's path would change"
    assert ($size == null or ($size.w > 0 and $size.h > 0)) $"obs: a page of ($size | to nuon)"
    $in | update sources { each {|src|
        let file = $src.settings?.local_file? | default ""
        if $src.id != "browser_source" or not ($file | str starts-with $"($from)/") { return $src }
        let drawn = if $size == null { {} } else { {width: $size.w, height: $size.h} }
        $src | update settings { merge $drawn | merge {local_file: ($file | str replace $from $to)} }
    } }
}

# A collection for this machine: its mic, with --machine also its canvas and webcam (the shared Streaming layout stays).
export def scene-render [cfg: record, src: path, --machine]: nothing -> string {
    let scene = open $src | scene-mic $cfg.mic | scene-unmute ($src | path dirname)
    assert ($scene.sources | is-not-empty) $"obs: ($src) has no sources"
    if not $machine { return ($scene | json-text) }

    let size = canvas-size $cfg
    let machine = $scene | scene-fit $size | scene-pages $LAYOUT_PLACEHOLDER (layout-dir) --size $size
        | if $cfg.webcam == null { $in } else {
        update sources { each {|src| if $src.id == "v4l2_input" { $src | upsert settings.device_id $cfg.webcam } else { $src } } }
    }
    assert ($machine.resolution == {x: $size.w, y: $size.h}) $"obs: ($src) is laid out for ($machine.resolution | to nuon), not ($size | to nuon)"
    $machine | json-text
}

# Keeps the live collection when it differs only in its portal token.
def scene-file [dest: path, text: string, mode: string]: nothing -> record {
    assert ($mode in ["600" "644"]) $"obs: ($dest) with mode ($mode)"
    assert ($text != "") $"obs: ($dest) would be empty"
    let live = if ($dest | path exists) { open --raw $dest } else { "" }
    let same = $live != "" and (($live | from json | strip-token) == ($text | from json | strip-token))
    file-text $dest (if $same { $live } else { $text }) --mode $mode
}

# Which repo collection a live one was last installed from, so backup can tell an edit obs has not loaded.
export def applied-file [live: path]: nothing -> path {
    assert ($live | str ends-with .json) $"obs: ($live) is no collection"
    xdg state dotfiles obs $"($live | path basename).applied"
}

export def scene-hash []: string -> string { from json | strip-token | to json --raw | hash sha256 }

# The encoder a profile's encoder json configures: the recording one, else the streaming one.
def json-encoder [cfg: record, file: path]: nothing -> oneof<string, nothing> {
    let name = $file | path basename
    assert ($name in [recordEncoder.json streamEncoder.json]) $"obs: ($name) configures no encoder"
    let offered = $options.record_encoder.choices ++ $options.stream_encoder.choices
    assert ([$cfg.record_encoder $cfg.stream_encoder] | compact | all { $in in $offered }) $"obs: an encoder that is none of ($offered)"
    if $name == "recordEncoder.json" { $cfg.record_encoder } else { $cfg.stream_encoder }
}

# The repo keeps the vaapi quality keys (qp, CQP); x264 rates by crf and obs's own nvenc by cqp.
export def encoder-native [encoder: oneof<string, nothing>]: record -> record {
    let json = $in
    if $json.qp? == null { return $json }
    assert ($json.crf? == null and $json.cqp? == null) "obs: two quality keys, qp and what it is renamed to"
    let native = match $encoder {
        "obs_x264" => {
            $json | rename --column {qp: crf}
            | if $in.rate_control? == "CQP" { update rate_control CRF } else { $in }
        }
        $e if ($e | default "" | str starts-with "obs_nvenc_") => ($json | rename --column {qp: cqp})
        _ => $json
    }
    let quality = [qp crf cqp] | where $it in $native
    assert (($quality | length) == 1) $"obs: ($encoder) got the quality keys ($quality | str join ', '), it reads one"
    $native
}

export def encoder-repo [encoder: oneof<string, nothing>]: record -> record {
    let json = $in | reject --optional vaapi_device
    assert ($json.qp? == null or ($json.crf? == null and $json.cqp? == null)) "obs: two quality keys, one would replace the other"
    let repo = match $encoder {
        "obs_x264" if $json.crf? != null => {
            $json | rename --column {crf: qp}
            | if $in.rate_control? == "CRF" { update rate_control CQP } else { $in }
        }
        $e if ($e | default "" | str starts-with "obs_nvenc_") and $json.cqp? != null => {
            $json | rename --column {cqp: qp}
        }
        _ => $json
    }
    assert ("vaapi_device" not-in $repo) "obs: this machine's render node would reach the repo"
    $repo
}

def encoder-json [cfg: record, src: path]: nothing -> string {
    let node = $cfg.vaapi_render_node
    assert ($node == null or ($node | str starts-with "/dev/dri/")) $"obs: ($node) is no render node"
    open $src | encoder-native (json-encoder $cfg $src)
    | if $cfg.vaapi_render_node == null { $in } else { upsert vaapi_device $cfg.vaapi_render_node } | json-text
}

export def repo-scenes []: nothing -> list<path> {
    let scenes = glob ($HERE | path join config scenes *.json) | sort
    assert ($scenes | is-not-empty) "obs: no collection in the repo"
    assert ($STREAMING_COLLECTION not-in ($scenes | path basename)) $"obs: ($STREAMING_COLLECTION) carries tokens, it belongs in secrets"
    $scenes
}

export def repo-profiles []: nothing -> list<path> {
    let files = glob ($HERE | path join config profiles * *)
    assert ($files | is-not-empty) "obs: no profile in the repo"
    assert ($SECRET_SERVICE not-in ($files | path basename)) $"obs: ($SECRET_SERVICE) holds the stream key, it belongs in secrets"
    $files
}

def scene-seed [seed: path]: nothing -> path {
    let source = host-seed ($seed | path dirname) ($seed | path basename)
    assert ($source | path exists) $"obs: no collection at ($source)"
    assert (($source | path basename) == ($seed | path basename)) $"obs: ($source) is another collection than ($seed | path basename)"
    $source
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
    let bare = $SELECT_BARE.SceneCollectionFile
    assert ($bare in (repo-scenes | path basename)) $"obs: a first start selects ($bare), which the repo lacks"
    for profile in [$SELECT_BARE.ProfileDir $SELECT_STREAMING.ProfileDir] {
        assert ($HERE | path join config profiles $profile | path exists) $"obs: a first start selects ($profile), which the repo lacks"
    }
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
    assert equal ($state.target | uniq --repeated) [] "obs: two sources write one file"
    let streaming = $state | where { ($in.target | path basename) == $STREAMING_COLLECTION }
    assert ($streaming | all { $in.mode == "600" }) "obs: the tokens' file is readable to all"
    let stray = $state.target | where { not ($in | str starts-with $"($obs)/") and not ($in | str ends-with .applied) }
    assert ($stray | is-empty) $"obs: ($stray | str join ', ') would be written under a running obs, only its own dir is checked"
    assert ($SECRET_SCENES == $STREAMING_COLLECTION) $"obs: ($SECRET_SCENES) is installed as ($STREAMING_COLLECTION), the backup looks it up by name"
    assert ($LAUNCH_FLAGS | str starts-with "--") $"obs: ($LAUNCH_FLAGS) is no flag"

    # obs saves its loaded collection and profile on exit, over anything written under it
    let obs_files = $state | where {|d| $d.target | str starts-with $obs }
    if (process-running obs) and ($obs_files | any {|d| not ($d.target | path exists) or (open --raw $d.target) != $d.content }) {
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
        (files-into (layout-dir) ...(glob config/layout/*))
        # obs saves its files 0644 over the 600 dot gives the Streaming collection
        (dir-private $obs)
        $mcp
        (desktop-exec com.obsproject.Studio.desktop obs --args [$LAUNCH_FLAGS])
    ]
}

def websocket-read [file: path]: nothing -> record { try { open $file | into record } catch { {} } }

# The config matches WEBSOCKET_SETTINGS and has a password; a running obs counts as ok, it rewrites the file on exit.
export def websocket-ok [file: path]: nothing -> bool {
    assert $WEBSOCKET_SETTINGS.auth_required "obs: any local program could drive it"
    assert $WEBSOCKET_SETTINGS.server_enabled "obs: neither the bar nor the mcp would reach it"
    assert ($WEBSOCKET_SETTINGS.server_port >= 1024) $"obs: port ($WEBSOCKET_SETTINGS.server_port) needs root"
    if (process-running obs) { return true }
    let config = websocket-read $file
    let matches = $WEBSOCKET_SETTINGS | items {|key, value| ($config | get --optional $key) == $value } | all { $in }
    $matches and ($config.server_password? | default "" | is-not-empty)
}

# Brings the config to WEBSOCKET_SETTINGS, keeping its password; also fixes one obs wrote itself before this linked.
export def websocket-init [file: path]: nothing -> nothing {
    assert ($WEBSOCKET_PASSWORD_LENGTH >= 16) $"obs: a password of ($WEBSOCKET_PASSWORD_LENGTH) can be guessed"
    mkdir ($file | path dirname)
    let config = websocket-read $file
    let password = $config.server_password? | default --empty { random chars --length $WEBSOCKET_PASSWORD_LENGTH }

    touch $file
    ^chmod 600 $file

    assert ((ls --long $file | get 0.mode) == "rw-------") $"obs: every local user could read the password in ($file)"
    $config | merge $WEBSOCKET_SETTINGS | upsert server_password $password | to json --indent 4 | save --force $file
    assert ((websocket-read $file).server_password? == $password) $"obs: ($file) does not hold its password"
}

# Writes the layout's colours and font as css variables; pages open in a running obs get them sent, others load the file.
export def theme [cfg: record, wallpaper: string] {
    let p = palette-rgb "obs layout"
    if $p == null { return [] }
    let roles = $p | app-roles
    let fg = $p.fg | readable-on $roles.bg
    let colours = {
        bg: $roles.bg, fg: $fg, accent: $roles.accent, accent-text: $roles.primary
        alt: (accent2-from $p $roles.accent $roles.bg | readable-on $roles.bg), dim: ($fg | dim-toward $roles.bg --ratio $LAYOUT_DIM_RATIO)
    } | items {|name, rgb| {$name: ($rgb | rgb-to-hex --prefix "#")} } | into record
    let font = (font-load).family
    assert ($colours | values | all { $in =~ '^#[0-9A-Fa-f]{6}$' }) $"obs: a colour css cannot read: ($colours | to nuon)"
    assert ($font !~ '["\\;{}\n]') $"obs: the font ($font) would end its css declaration"
    assert ($colours.fg != $colours.bg) "obs: the layout's text would be invisible"
    let palette = $colours | insert font $'"($font)"'
    let css = $palette | items {|name, value| $"    --($name): ($value);" } | str join "\n"
    let send = [($HERE | path join scripts obs-layout-recolor.nu) ($palette | to json --raw)]
    file-text (layout-dir | path join palette.css) $":root {\n($css)\n}\n" --generated --then $send
}

# Skips a collection obs has not loaded; drops a machine copy equal to its --seed render; never stores the portal token.
export def scene-back [cfg: record, live: path, src: path, dest: path, --machine, --seed: path]: nothing -> nothing {
    assert (($live | path basename) == ($src | path basename)) $"obs: ($live) would be written back into ($src)"
    assert ($seed == null or $machine) $"obs: a seed renders for one machine, ($live) is compared with it as shared"
    assert (($dest | path basename) == ($live | path basename)) $"obs: ($live) would be written to ($dest)"
    if not ($live | path exists) { return }
    let applied = applied-file $live

    if ($applied | path exists) and (open --raw $applied) != (scene-render $cfg $src --machine=$machine | scene-hash) {
        log-warn $"($src) has edits obs has not loaded, kept it; close obs and dot apply --user creating/obs"
        return
    }

    let saved = open $live | strip-token
    if ($saved.sources | is-empty) { error make {msg: $"obs: ($live) has no sources left, kept ($src)"} }

    let saved = if $machine or $saved.AuxAudioDevice1?.settings?.device_id? != $cfg.mic { $saved } else {
        $saved | scene-mic (open $src | get --optional AuxAudioDevice1.settings.device_id)
    }

    let unchanged = $seed != null and ($saved | scene-items {|item| $item }) == (
        scene-render $cfg $seed --machine | from json | strip-token | scene-items {|item| $item }
    )

    let next = if $unchanged { rm --force $dest; $seed } else {
        mkdir ($dest | path dirname)
        $saved | if $machine { scene-pages (layout-dir) $LAYOUT_PLACEHOLDER } else { $in } | json-text | save --force $dest
        $dest
    }

    # next is the next link's source: record it as loaded, or the next backup takes its own write for a repo edit
    assert ($PORTAL_TOKEN not-in (open --raw $next)) $"obs: a portal token reached ($next)"
    if ($applied | path exists) { scene-render $cfg $next --machine=$machine | scene-hash | save --force $applied }
}

# Writes a live profile back to the repo: placeholders stay, paths under this user's dirs become placeholders again.
export def profile-back [live: path, repo: path]: nothing -> nothing {
    assert ($live != $repo) $"obs: ($repo) would be read while it is written"
    # videos first, it is under home
    let dirs = [[path placeholder]; [(user-dir VIDEOS) "@XDG_VIDEOS@"] [$nu.home-dir "@HOME@"]]
    let placeholders = ini-rows (open --raw $repo) | where {|r| $r.value != null and $r.value =~ '^@[A-Z_]+@$' }
    assert ($placeholders | is-not-empty) $"obs: ($repo) has no placeholder left, it would take this machine's paths"

    if (open --raw $live | str trim) == "" { error make {msg: $"obs: ($live) is empty, kept ($repo)"} }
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
        for file in [$streaming_secret $service_secret] {
            assert not ($file | str starts-with $HERE) $"obs: ($file) would put the stream's tokens into the public tree"
        }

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
        assert ($repo | str starts-with ($HERE | path join config)) $"obs: ($repo) is no profile of this module"

        if ($repo | path basename) == "basic.ini" {
            profile-back $live $repo
        } else {
            open $live | encoder-repo (json-encoder $cfg $repo) | json-text | save --force $repo
        }
    }
}
