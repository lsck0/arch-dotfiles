#!/usr/bin/env -S nu --no-config-file
# Re-pins s14-client.nuon after a PD2 patch: md5 from metadata.json checked, sha256 recorded.

use std/assert
use ../../../../scripts/lib/log.nu [log-note log-warn]
use ../../../../scripts/lib/state.nu [tmp-dir-run]

export const S14_URL = "https://pd2-client-files.projectdiablo2.com"
const OUT = path self ../config/s14-client.nuon

# The client's files and their md5s as the official metadata.json lists them now.
def metadata-load []: nothing -> table<md5: string, name: string> {
    assert ($S14_URL =~ '^https://[^/]+$') $"metadata-load: ($S14_URL) is no bare https host"
    http get $"($S14_URL)/metadata.json" | get checksum | parse "{md5}  {name}"
}

# The files whose md5 in metadata.json is no longer the pinned one, added and dropped files included: a patch day.
def s14-drifted [pinned: table]: nothing -> list<string> {
    assert ($pinned | is-not-empty) "s14-drifted: no pinned file, a patch day would look like any other"
    assert ($pinned.md5 | all { $in =~ '^[0-9a-f]{32}$' }) "s14-drifted: a pin is no md5"
    let live = metadata-load
    let changed = $live | where {|f| ($pinned | where name == $f.name | get --optional 0.md5) != $f.md5 } | get name
    let drifted = $changed ++ ($pinned | where name not-in $live.name | get name)
    assert equal ($drifted | uniq) $drifted "s14-drifted: a file is named twice"
    $drifted
}

# gaming/d2launcher's update verb: warns once PD2 patched the S14 client in place, before the pinned fetches fail an apply.
export def update [cfg: record]: nothing -> nothing {
    assert ($OUT | path exists) $"update: no ($OUT)"
    # an unreachable client host says nothing about a patch, so it is only noted
    let drifted = try { s14-drifted (open $OUT) } catch {|e| log-note $"pd2: S14 patch check skipped: ($e.msg)"; return }
    if ($drifted | is-not-empty) {
        log-warn $"pd2: PD2 patched the S14 client \(($drifted | str join ', ')\); run configs/gaming/d2launcher/scripts/pd2-pin.nu"
    }
}

def main []: nothing -> nothing {
    let rows = tmp-dir-run {|work|
        let files = metadata-load | sort-by { $in.name | str lowercase }
        $files | each {|f|
            # names become paths here and in the apply's fetches: one leaving the client dir is refused
            if ($f.name | path basename) != $f.name or $f.name in [. ..] { error make {msg: $"($f.name): not a plain file name"} }
            let dest = $work | path join $f.name
            http get --raw $"($S14_URL)/($f.name | url encode)" | save --force $dest
            let md5 = open --raw $dest | hash md5
            if $md5 != $f.md5 { error make {msg: $"($f.name): md5 ($md5), the manifest says ($f.md5)"} }

            {name: $f.name, sha256: (open --raw $dest | hash sha256), md5: $f.md5}
        }
    }

    if ($rows | is-empty) { error make {msg: $"($S14_URL)/metadata.json lists no file, ($OUT) stays"} }
    let body = $rows | each { $"    [($in.name | to json) \"($in.sha256)\" \"($in.md5)\"]" } | str join "\n"

    [
        $"# Season 14 Alliance client files from ($S14_URL)/, pinned by sha256; md5 is the"
        "# official metadata.json's. Regenerate with pd2-pin.nu when PD2 patches the client."
        "["
        "    [name sha256 md5];"
        $body
        "]"
    ] | to text | save --force $OUT

    print $"($rows | length) files pinned in ($OUT)"
}
