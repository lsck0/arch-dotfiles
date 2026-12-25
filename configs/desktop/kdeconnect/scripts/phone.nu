#!/usr/bin/env -S nu --no-config-file
# Files, links and text to the paired phone over KDE Connect; what the phone sends lands on its own.

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib proc.nu) [notify]

use std/assert

const APP = "phone"
const URI_LIST = "text/uri-list"
const TEXT_TYPES = ["text/plain;charset=utf-8" text/plain UTF8_STRING STRING TEXT]
const URL_PATTERN = '^[a-zA-Z][a-zA-Z0-9+.-]*://\S+$'

# One share target: an existing path is a file, a single scheme:// word a link (file:// included), the rest text.
export def share-target [target: string, exists: bool]: nothing -> record<kind: string, value: string> {
    if $exists {
        let file = $target | path expand
        assert ($file | str starts-with "/") $"share-target: the daemon has another working directory, it cannot open ($file)"
        return {kind: file, value: $file}
    }
    let trimmed = $target | str trim
    if $trimmed =~ $URL_PATTERN {
        assert equal ($trimmed | split row --regex '\s+' | length) 1 $"share-target: more than a link: ($trimmed)"
        return {kind: url, value: $trimmed}
    }
    assert ($target !~ $URL_PATTERN) $"share-target: the link ($target) sent as text"

    {kind: text, value: $target}
}

# The entries of a text/uri-list, comments and blank lines dropped.
export def uri-list-parse [text: string]: nothing -> list<string> {
    let entries = $text | lines | each { str trim } | where { $in != "" and not ($in | str starts-with "#") }
    assert ($entries | all { $in !~ '^(#|\s|$)' }) $"uri-list-parse: a comment or a blank among ($entries)"
    assert (($entries | length) <= ($text | lines | length)) $"uri-list-parse: ($entries | length) entries, one per line at most"
    $entries
}

# What the clipboard offers to share: uri-list (copied files), text, or none (an image alone, empty).
export def clipboard-source [types: list<string>]: nothing -> string {
    assert ($types | all { $in !~ '\n' }) "clipboard-source: the listing passed as one type"
    assert ($URI_LIST not-in $TEXT_TYPES) "clipboard-source: copied files would go out as text"
    if $URI_LIST in $types { return uri-list }
    if ($types | any { $in in $TEXT_TYPES }) { return text }
    "none"
}

# The one paired, reachable device in `kdeconnect-cli --list-available --id-name-only`'s output.
export def device-pick [listing: string]: nothing -> record<id: string, name: string> {
    let devices = $listing | lines | parse --regex '^(?<id>\S+) (?<name>.*)$'
    assert (($devices | length) <= ($listing | lines | length)) "device-pick: more devices than lines"

    match ($devices | length) {
        0 => { error make --unspanned {msg: "phone not reachable"} }
        1 => {
            let picked = $devices | first
            assert ($listing | str contains $"($picked.id) ($picked.name)") $"device-pick: ($picked) is not in the listing"
            $picked
        }
        _ => { error make --unspanned {msg: $"($devices | length) devices reachable: ($devices.name | str join ', ')"} }
    }
}

# device: one id out of several reachable, as the bar's per-device buttons name it
def device-reachable [device?: string]: nothing -> record<id: string, name: string> {
    let listing = ^kdeconnect-cli --list-available --id-name-only | complete | get stdout
    let listing = if $device == null { $listing } else { $listing | lines | where ($it | str starts-with $"($device) ") | str join "\n" }
    let picked = device-pick $listing
    let asked = if $device == null { "" } else { $"($device) " }
    assert ($"($picked.id) ($picked.name)" | str starts-with $asked) $"device-reachable: ($picked.id) instead of ($device)"
    $picked
}

def clipboard-targets []: nothing -> list<string> {
    let types = ^wl-paste --list-types | complete
    let source = if $types.exit_code == 0 { clipboard-source ($types.stdout | lines) } else { "none" }
    assert ($source in [uri-list text none]) $"clipboard-targets: no case for ($source)"

    match $source {
        "uri-list" => { uri-list-parse (^wl-paste --no-newline --type $URI_LIST) }
        "text" => { [(^wl-paste --no-newline)] }
        _ => { error make --unspanned {msg: "clipboard holds no text or files"} }
    }
}

def --wrapped kdeconnect [device: record, ...args: string] {
    assert ($device.id !~ '\s') $"kdeconnect: ($device.id) is no id alone"
    assert ($device.id != "") "kdeconnect: no device to send to"
    assert ($args | is-not-empty) "kdeconnect: nothing to do with the device"
    assert ($args.0 | str starts-with "--") $"kdeconnect: ($args.0) is no action of kdeconnect-cli"
    let out = ^kdeconnect-cli --device $device.id ...$args | complete
    if $out.exit_code != 0 { error make --unspanned {msg: ($out.stderr | str trim)} }
}

def report [notify: bool, title: string, body: string = "", --error] {
    assert ($title != "") "report: a message without a title"
    assert ($title !~ '\n') $"report: a title of several lines: ($title)"
    print --stderr=$error ([$title $body] | where $it != "" | str join ": ")
    if $notify { notify $APP $title $body | ignore }
}

def attempt [notify: bool, action: closure] {
    try { do $action } catch {|e| report $notify "Not sent" $e.msg --error; exit 1 }
}

def main [] { help main }

# Shares files, links and text with the phone; without a target, what the clipboard holds.
def "main share" [...targets: string, --notify, --device: string]: nothing -> nothing {
    attempt $notify {
        let device = device-reachable $device
        let clipboard = $targets | is-empty
        let raw = if $clipboard { clipboard-targets } else { $targets }
        # copied text is a file only as an absolute path: a copied word would resolve against wherever phone runs
        let items = $raw | each {|t| share-target $t ((not $clipboard or ($t | str starts-with "/")) and ($t | path exists)) }
        assert equal ($items | length) ($raw | length) "phone share: a target got lost"
        let odd = $items | where kind not-in [file url text]
        assert ($odd | is-empty) $"phone share: neither shared nor sent as text: ($odd)"
        let urls = $items | where kind != text | get value

        assert (($urls | length) <= ($items | length)) "phone share: more links and files than targets"
        if ($urls | is-not-empty) { kdeconnect $device --share ...$urls }
        for text in ($items | where kind == text | get value) { kdeconnect $device --share-text $text }

        report $notify $"Sent to ($device.name)" ($items | length | $"($in) item(if $in != 1 { 's' })")
    }
}

# The desktop clipboard onto the phone's clipboard.
def "main clipboard" [--notify, --device: string]: nothing -> nothing {
    attempt $notify {
        let device = device-reachable $device
        assert ($device.id != "") "phone clipboard: no device to send to"
        kdeconnect $device --send-clipboard
        report $notify $"Clipboard sent to ($device.name)"
    }
}
