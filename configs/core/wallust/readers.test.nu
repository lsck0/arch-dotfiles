#!/usr/bin/env -S nu --no-config-file
# Keys a tool reading a pywal file by convention requires: checked in its template while the tool is set up.

const REPO = path self ../../..
const TEMPLATES = path self config/templates/wal

# present: a repo file and a string in it saying the reader is set up; key: what it requires in that template
const KEYS = [
    [reader present needle file key];
    ["pywalfox (desktop/firefox), refuses colors.json without it" configs/desktop/firefox/mod.nu 'pywalfox update' colors.json '"wallpaper":']
]

def main [] {
    # a renamed module or template would skip its row, and the check would pass on nothing
    let gone = $KEYS | where {|r| not ($TEMPLATES | path join $r.file | path exists) or not ($REPO | path join $r.present | path exists) }
    if ($gone | is-not-empty) { error make {msg: $"readers.test: no file for ($gone.reader | str join ', ')"} }
    let keyless = $KEYS | where {|r|
        let path = $REPO | path join $r.present
        let template = $TEMPLATES | path join $r.file
        let uses = ($path | path exists) and (open --raw $path | str contains $r.needle)
        let has_key = ($template | path exists) and (open --raw $template | str contains $r.key)
        $uses and not $has_key
    }
    if ($keyless | is-not-empty) {
        let lines = $keyless | each { $"($in.key) in ($in.file) for ($in.reader)" } | str join ", "
        error make {msg: $"readers.test: a wallust template lacks ($lines)"}
    }
}
