#!/usr/bin/env -S nu --no-config-file --stdin

const HERE = path self | path expand | path dirname
use ($HERE | path join ../../scripts/lib/shell.nu) [xdg-path]

const IMAGE_MIMES = [image/png image/jpeg image/webp image/gif image/bmp image/tiff]
const TEXT_MIMES = [UTF8_STRING STRING]
const PASSWORD_HINT = "x-kde-passwordManagerHint"
const PASS_SLEEPER = "^password store sleep on display"
const PASS_SLEEPER_SETTLE = 200ms
const PASS_SLEEPER_AGE_MAX_S = 1
const IMAGE_FETCH_TIMEOUT = "2s"
# utf-16 without a bom: at least three quarters of the units carry a nul byte, all on one side
const NUL_SHARE_MIN = 0.75
const NUL_SHARE_OTHER_MAX = 0.25
# the share is settled long before this, and the hex split costs about a second per MB
const SNIFF_BYTES = 8192
const CONTROL_CHARS = '[\x00-\x08\x0E-\x1A\x1C-\x1F]'
# a bigger copy (a log, a dump) stays out of history: every save rewrites the whole file and search scans it
const TEXT_BYTES_MAX = 262144

def text-emit []: binary -> nothing {
    let raw = $in
    let size = $raw | bytes length
    if $size == 0 or $size > $TEXT_BYTES_MAX { return }
    let has_bom = [0x[FFFE] 0x[FEFF]] | any {|bom| $raw | bytes starts-with $bom }
    let nuls = if not $has_bom and $size mod 2 == 0 and ($raw | bytes index-of 0x[00]) >= 0 {
        let sample = $raw | bytes at 0..<$SNIFF_BYTES
        let pairs = $sample | encode hex | parse -r '(?<even>..)(?<odd>..)'
        {units: (($sample | bytes length) / 2), even: ($pairs | where even == "00" | length), odd: ($pairs | where odd == "00" | length)}
    }
    let encoding = if $has_bom {
        "utf-16le"
    } else if $nuls != null and ($nuls.even + $nuls.odd) >= $nuls.units * $NUL_SHARE_MIN {
        if $nuls.odd >= $nuls.units * $NUL_SHARE_MIN and $nuls.even < $nuls.units * $NUL_SHARE_OTHER_MAX {
            "utf-16le"
        } else if $nuls.even >= $nuls.units * $NUL_SHARE_MIN and $nuls.odd < $nuls.units * $NUL_SHARE_OTHER_MAX {
            "utf-16be"
        }
    }

    # encoding_rs sniffs a bom itself, so utf-16le stands for either byte order then
    let utf16 = if $encoding != null { $raw | decode $encoding }
    let text = if $utf16 != null and ($has_bom or $utf16 !~ $CONTROL_CHARS) { $utf16 } else { $raw | decode utf-8 }

    {type: text, text: $text} | to json -r | print
}

def image-emit [mime: string, dir: string]: binary -> nothing {
    let raw = $in
    if ($raw | bytes length) == 0 { return }
    let path = [$dir $"($raw | hash sha256).($mime | str replace image/ '' | str replace jpeg jpg)"] | path join
    if not ($path | path exists) { $raw | save $path }
    {type: image, mime: $mime, path: $path, capturedAt: (date now | format date "%Y-%m-%d %H:%M")} | to json -r | print
}

def offer-types []: nothing -> list<string> { ^wl-paste --list-types | complete | get stdout | lines }

def main [mime?: string] {
    # only the watch modes get the offer on stdin; the bare call must not wait on it
    let input = if $mime != null { $in | into binary }
    # tmpfs: a copied secret never reaches the disk or a backup
    let image_dir = xdg-path runtime quickshell clipboard-images
    mkdir $image_dir

    # a watch mode trusts only CLIPBOARD_STATE: wl-paste sets it from the offer on stdin (sensitive for the password
    # hint), while a live --list-types may already describe the next copy
    if $mime != null and $env.CLIPBOARD_STATE? != "data" { return }
    let types = if $mime == null { offer-types } else { [] }
    if $PASSWORD_HINT in $types { return }

    # pass -c starts its clearing sleeper right after a plain wl-copy: only a fresh one marks this offer as a secret
    sleep $PASS_SLEEPER_SETTLE
    let sleepers = ^pgrep -u (^id -u) -f $PASS_SLEEPER | complete | get stdout | lines
    if ($sleepers | is-not-empty) and (^ps -o etimes= -p ($sleepers | str join ",") | lines | any { into int | $in <= $PASS_SLEEPER_AGE_MAX_S }) {
        return
    }

    match $mime {
        "text" => { $input | text-emit }
        $m if $m != null and ($m starts-with image/) => { $input | image-emit $m $image_dir }
        _ => {
            let image = $IMAGE_MIMES | where $it in $types | get 0?
            let raw = if $image != null {
                ^timeout $IMAGE_FETCH_TIMEOUT wl-paste --type $image | complete | get stdout | into binary
            } else if ($types | any { $in starts-with text/ or $in in $TEXT_MIMES }) {
                ^wl-paste --type text --no-newline | complete | get stdout | into binary
            }
            # nothing ties the fetch to the listed offer: a copy in between changes the types, and then nothing is kept
            if $raw == null or (offer-types) != $types { return }
            if $image != null { $raw | image-emit $image $image_dir } else { $raw | text-emit }
        }
    }
}
