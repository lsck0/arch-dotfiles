#!/usr/bin/env -S nu --no-config-file
# What obs gets and what comes back: encoder keys, output sizes, collections and profiles survive the round trip between
# the repo and a machine, a portal token and a machine's own values never reach the repo, the websocket keeps its password.

use std/assert
use checks.nu [check checks-exit sandbox-dirs]
use mod.nu [
    ITEM_RELATIVE_KEYS WEBSOCKET_SETTINGS applied-file canvas-size encoder-native encoder-repo obs-dir options
    profile-back
    profile-values repo-profiles repo-scenes scene-back scene-hash scene-mic scene-pages scene-render scene-unmute strip-token
    websocket-init websocket-ok
]
use module.nu [file-render]

const SEEDS = path self config/scenes
const LAYOUT_TEST = path self test/layout-test.js
const LAYOUT = path self config/layout
const DEVICE = "/dev/dri/by-path/pci-0000:03:00.0-render"
const MIC = "alsa_input.usb-test"
const WEBCAM = "/dev/v4l/by-id/usb-test-video-index0"
const TOKEN = "portal-token-of-the-test"

def config-of [changes: record]: nothing -> record {
    let config = $options | items {|name, option| {$name: ($option.default? | default null)} } | into record | merge $changes
    assert (($config | columns) == ($options | columns)) "the test sets an option obs does not have"
    assert ($config.virtualcam_height != null) "the heights have no default"
    $config
}

def machine []: nothing -> record {
    let cfg = config-of {
        canvas: "3840x2160", mic: $MIC, webcam: $WEBCAM, vaapi_render_node: $DEVICE
        record_encoder: av1_ffmpeg_vaapi_tex, stream_encoder: ffmpeg_vaapi_tex
    }
    assert ($cfg.record_encoder in $options.record_encoder.choices) "the test records with an encoder that is no choice"
    assert ($cfg.stream_encoder in $options.stream_encoder.choices) "the test streams with an encoder that is no choice"
    $cfg
}

def encoder-rows []: nothing -> list<record> {
    let quality = {keyint_sec: 2, qp: 18, rate_control: CQP}
    let native = {
        obs_x264: {keyint_sec: 2, crf: 18, rate_control: CRF}
        obs_nvenc_h264_tex: {keyint_sec: 2, cqp: 18, rate_control: CQP}
        ffmpeg_vaapi_tex: $quality
    }
    assert ($options.stream_encoder.choices | all { $in in $native }) "an encoder choice without a case here"
    let bitrate = {bitrate: 6000, rate_control: CBR}

    let rows = $native | items {|encoder, want|
        [
            (check $"($encoder): keys it reads" $want ($quality | encoder-native $encoder))
            (check $"($encoder): back in the repo" $quality ($want | encoder-repo $encoder))
            (check $"($encoder): a bitrate stays one" $bitrate ($bitrate | encoder-native $encoder | encoder-repo $encoder))
            (check $"($encoder): render node stays here" $quality ($want | insert vaapi_device $DEVICE | encoder-repo $encoder))
        ]
    } | flatten
    assert (($rows | length) == 12) $"($rows | length) encoder checks, wants four for each of three"
    $rows
}

def size-rows []: nothing -> list<record> {
    let cases = [
        [canvas virtualcam stream];
        ["3840x2160" [1280 720] "1920x1080"]
        ["3440x1440" [1720 720] "2580x1080"]
        ["1080x1920" [406 720] "608x1080"]
        # never scaled up
        ["1024x600" [1024 600] "1024x600"]
    ]
    assert ($cases | is-not-empty) "no canvas to size outputs for"

    let rows = $cases | each {|c|
        let values = profile-values (machine | update canvas $c.canvas)
        [
            (check $"virtual camera from ($c.canvas)" $c.virtualcam [$values.VIRTUALCAM_W $values.VIRTUALCAM_H])
            (check $"stream from ($c.canvas)" $c.stream $values.STREAM_RES)
        ]
    } | flatten
    let refused = ["1920" "1920x" "0x1080" "1920x1080x2"] | where {|canvas|
        try { canvas-size (machine | update canvas $canvas); false } catch { true }
    }
    assert equal ($refused | length) 4 $"a canvas that is no WxH was taken, refused only ($refused)"
    $rows | append (check "no canvas set" {w: 1920, h: 1080} (canvas-size (config-of {})))
}

def item [pos: record, bounds: record]: nothing -> record {
    assert ($pos != $bounds) "an item that cannot tell its place from its size"
    assert ($ITEM_RELATIVE_KEYS | is-not-empty) "no relative key to drop"
    $ITEM_RELATIVE_KEYS | reduce --fold {id: 1, pos: $pos, bounds: $bounds} {|key, item| $item | insert $key {x: 9, y: 9} }
}

def collection [changes: record = {}]: nothing -> record {
    let scene = {
        name: Test, resolution: {x: 1920, y: 1080}
        AuxAudioDevice1: {name: "Mic/Aux", muted: true, settings: {device_id: default}}
        sources: [
            {id: scene, name: Main, settings: {items: [(item {x: 960, y: 540} {x: 480, y: 270})]}}
            {id: v4l2_input, name: Camera, muted: true, settings: {device_id: "/dev/video0"}}
            {id: "pipewire-screen-capture-source", name: Screen, settings: {RestoreToken: $TOKEN, ShowCursor: true}}
        ]
    } | merge $changes
    assert ($scene.sources.id | any { $in == scene }) "a collection without a scene"
    assert (($scene | to json) | str contains $TOKEN) "a collection without the token the rows look for"
    $scene
}

def scene-rows [root: path]: nothing -> list<record> {
    let own = $root | path join scenes own
    mkdir $own
    collection | to json | save ($own | path join Test.json)
    let render = scene-render (machine) ($own | path join Test.json) --machine | from json
    let main = $render.sources | where id == scene | first | get settings.items.0

    let stripped = collection | strip-token | to json
    assert not ($stripped | str contains $TOKEN) "the portal token survives strip-token"
    assert ($stripped | str contains ShowCursor) "strip-token drops more than the token"

    # every collection of the repo, as two machines would get it
    let repo = repo-scenes | each {|seed|
        [["3840x2160" 3840] ["1280x720" 1280]] | each {|canvas|
            let scene = scene-render (machine | update canvas $canvas.0) $seed --machine | from json
            let muted = $scene.sources | where { $in.muted? == true } | length
            check $"($seed | path basename) on ($canvas.0)" [$canvas.1 0] [$scene.resolution.x $muted]
        }
    } | flatten

    [
        (check "an item keeps its place on a larger canvas" {id: 1, pos: {x: 1920, y: 1080}, bounds: {x: 960, y: 540}} $main)
        (check "the machine's mic" $MIC $render.AuxAudioDevice1.settings.device_id)
        (check "the machine's webcam" $WEBCAM ($render.sources | where id == v4l2_input | first | get settings.device_id))
        (check "a machine's own copy keeps its mutes" true ($render.sources | where id == v4l2_input | first | get muted))
        (check "a shared seed renders unmuted" [false false] (
            collection | scene-unmute $SEEDS | [$in.AuxAudioDevice1.muted ($in.sources | any { $in.muted? == true })]
        ))
        (check "no mic set keeps the collection's" default (collection | scene-mic null | get AuxAudioDevice1.settings.device_id))
    ] ++ $repo
}

# scene-back: what a closed obs left behind, stored for this machine.
def scene-back-rows [root: path]: nothing -> list<record> {
    let cfg = machine
    let live = obs-dir | path join basic scenes Test.json
    let seed = $root | path join seeds Test.json
    let own = $root | path join seeds host Test.json
    let applied = applied-file $live
    [$live $seed $applied] | each { mkdir ($in | path dirname) } | ignore

    collection | strip-token | to json | save $seed
    let text = scene-render $cfg $seed --machine
    let loaded = $text | scene-hash
    assert ($seed != $own) "the seed is the machine's own copy"
    $loaded | save $applied

    # obs saved an edit, with a token
    $text | from json | update name Edited
    | update sources { each {|s| if $s.name == Screen { $s | upsert settings.RestoreToken $TOKEN } else { $s } } }
    | to json | save $live
    scene-back $cfg $live $seed $own --machine --seed $seed
    assert ($own | path exists) "an edit made in obs was not stored"
    let stored = open --raw $own
    let recorded = open --raw $applied

    # undone in obs: the seed says it all again
    $text | save --force $live
    scene-back $cfg $live $own $own --machine --seed $seed
    let gone = not ($own | path exists)

    # the repo changed and obs has not loaded it
    collection {name: "Edited in the repo"} | strip-token | to json | save --force $seed
    let before = open --raw $seed
    scene-back $cfg $live $seed $own --machine --seed $seed

    [
        (check "an edit is stored" Edited ($stored | from json | get name))
        (check "its token is not" false ($stored | str contains $TOKEN))
        (check "the stored one counts as loaded" true ($recorded != $loaded))
        (check "a copy equal to its seed is dropped" true $gone)
        (check "a repo edit obs has not loaded is kept" [$before false] [(open --raw $seed) ($own | path exists)])
    ]
}

# A profile as a machine gets it, saved by obs unchanged, is the repo's again, placeholders and all.
def profile-rows [root: path]: nothing -> list<record> {
    let values = profile-values (machine)
    let profiles = repo-profiles | where ($it | path basename) == basic.ini
    assert ($profiles | is-not-empty) "no basic.ini in the repo"
    let dir = $root | path join profile
    mkdir $dir

    let rows = $profiles | each {|repo|
        let name = $repo | path dirname | path basename
        let live = $dir | path join $"($name).live"
        let back = $dir | path join $"($name).repo"
        let content = file-render $repo $live $values | get content
        $content | save $live
        cp $repo $back
        profile-back $live $back

        # a path chosen in obs, under a dir another login has elsewhere
        let elsewhere = $dir | path join $"($name).elsewhere"
        $content | str replace --regex --multiline '^FilePath=.*$' $"FilePath=($nu.home-dir)/recordings" | save $elsewhere
        let moved = $dir | path join $"($name).moved"
        open --raw $repo | str replace --regex --multiline '^FilePath=.*$' "FilePath=/srv/old" | save $moved
        profile-back $elsewhere $moved

        [
            (check $"($name): every placeholder is filled" [] ($content | parse --regex '(?<key>@[A-Z_]+@)' | get key))
            (check $"($name): comes back as it was" (open --raw $repo | str trim) (open --raw $back | str trim))
            (check $"($name): a path under the home" ["FilePath=@HOME@/recordings"] (open --raw $moved | lines | where $it starts-with "FilePath="))
        ]
    } | flatten
    assert (($rows | length) == 3 * ($profiles | length)) "a profile was skipped"
    $rows
}

def websocket-rows []: nothing -> list<record> {
    let file = obs-dir | path join plugin_config obs-websocket config.json
    assert not ($file | path exists) "the sandbox has a websocket config already"
    websocket-init $file
    let first = open $file
    # obs writes its own on a first start: the server off
    $first | merge {server_enabled: false, server_port: 1, kept: yes} | to json | save --force $file
    ^chmod 644 $file
    websocket-init $file
    let second = open $file
    assert ($first.server_password | is-not-empty) "a server without a password"

    [
        (check "the password is kept" $first.server_password $second.server_password)
        (check "the server is on again" $WEBSOCKET_SETTINGS ($second | select ...($WEBSOCKET_SETTINGS | columns)))
        (check "another key of obs stays" yes $second.kept)
        (check "only the login reads it" "rw-------" (ls --long $file | get 0.mode))
        (check "a finished config is not written again" true (websocket-ok $file))
    ]
}

# The layout: its pages exist, are found on the machine and come back as placeholders.
def layout-rows []: nothing -> list<record> {
    let seed = $SEEDS | path join Layout.json
    let dir = obs-dir | path join layout
    let repo = open $seed
    let live = scene-render (machine) $seed --machine | from json
    let pages = {|c| $c.sources | where id == browser_source | get settings }
    let names = do $pages $repo | get local_file | path basename
    assert ($names | all { $LAYOUT | path join $in | path exists }) $"a scene shows a page the repo lacks: ($names | to nuon)"

    let script = ^node $LAYOUT_TEST | complete

    [
        (check "the pages' path" [$dir] (do $pages $live | get local_file | path dirname | uniq))
        (check "the pages' size" [[3840 2160]] (do $pages $live | each { [$in.width $in.height] } | uniq))
        (check "the pages go back as they were" (do $pages $repo | get local_file) (do $pages ($live | scene-pages $dir "@LAYOUT@") | get local_file))
        (check "the pages' script" [0 ""] [$script.exit_code $script.stderr])
    ]
}

def main []: nothing -> nothing {
    let root = mktemp --directory --tmpdir dot-obs-test-XXXXXX
    let rows = try {
        with-env (sandbox-dirs $root) {
            assert (obs-dir | str starts-with $root) $"(obs-dir) is the live obs's"
            [(encoder-rows) (size-rows) (scene-rows $root) (scene-back-rows $root) (profile-rows $root) (websocket-rows) (layout-rows)] | flatten
        }
    } catch {|e| rm --recursive --force $root; error make $e }
    rm --recursive --force $root
    assert not ($root | path exists) $"($root) is left behind"
    checks-exit obs.test $rows
}
