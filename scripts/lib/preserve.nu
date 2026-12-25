# preserved/, the ~/sync write guard and the one tty question.

use std/assert
use log.nu *
use state.nu [dir-create state-dir path-kind clock-now]

const STAMP = '\.(\d{14})(\.\d+)?$'
const STAMP_FORMAT = "%Y%m%d%H%M%S"
const SYNC_ANY = '^/home/[^/]+/sync(/|$)'

export def preserve-dir []: nothing -> path {
    let dir = state-dir | path join preserved
    assert ($dir | str starts-with "/") $"preserve-dir: ($dir) depends on the working directory"
    $dir
}

# Refuses a write under ~/sync: it would collide with syncthing's copy; --link: replacing a link into it is no write.
export def sync-guard [path: path, --link]: nothing -> nothing {
    # realpath reads an empty path as an error and a home of / as every sync dir
    assert ($path != "") "sync-guard: no path to guard"
    let sync_dir = (^realpath -m ($nu.home-dir | path join sync))
    let target = if $link { ^realpath -m ($path | path dirname) | path join ($path | path basename) } else { ^realpath -m $path }
    assert ($sync_dir | str starts-with "/") $"sync-guard: ($sync_dir) guards nothing"
    assert ($target | str starts-with "/") $"sync-guard: ($path) resolved to ($target)"

    if $target == $sync_dir or ($target | str starts-with $"($sync_dir)/") or $target =~ $SYNC_ANY {
        error make {msg: $"refusing to write ($path), ~/sync belongs to syncthing"}
    }
}

# Kept under preserved/, never beside the original where a scanning dir loads it; --copy keeps path's inode.
export def preserve-aside [path: path, --copy]: nothing -> any {
    if (path-kind $path) == "" { return null }
    let base = $"(preserve-dir)(^realpath -ms $path).(clock-now | format date $STAMP_FORMAT)"
    assert ($base | str starts-with $"(preserve-dir)/") $"preserve-aside: ($base) is not under (preserve-dir)"
    assert ($base =~ $STAMP) $"preserve-aside: ($base) carries no stamp, preserve-copies would not find it"
    mut dest = $base
    mut n = 0

    while (path-kind $dest) != "" {
        $n += 1
        $dest = $"($base).($n)"
    }

    dir-create ($dest | path dirname)

    if $copy {
        let tmp = $"($dest).dot-new.($nu.pid)"
        let copied = ^cp -a $path $tmp | complete

        if $copied.exit_code != 0 {
            rm --force --recursive $tmp
            error make {msg: $"($path): could not preserve to ($dest): ($copied.stderr | str trim)"}
        }

        ^mv -n $tmp $dest
        if (path-kind $tmp) != "" { rm --force --recursive $tmp; error make {msg: $"($path): preserve raced, ($dest) already existed"} }
    } else {
        let moved = ^mv -n $path $dest | complete
        if $moved.exit_code != 0 { error make {msg: $"($path): could not preserve to ($dest): ($moved.stderr | str trim)"} }
        # `mv -n` exits 0 and moves nothing when dest raced into existence: only a gone source proves the move
        if (path-kind $path) != "" { error make {msg: $"($path): preserve raced, ($dest) already existed"} }
    }
    assert ((path-kind $dest) != "") $"preserve-aside: ($path) is not at ($dest)"
    assert (((path-kind $path) != "") == $copy) $"preserve-aside: copy ($copy), ($path) is now '(path-kind $path)'"

    log-info $"($path): the earlier copy kept as ($dest)"

    $dest
}

# The preserved copies of path still under preserved/, oldest first.
export def preserve-copies [path: path]: nothing -> list<string> {
    let base = $"(preserve-dir)(^realpath -ms $path)"
    let dir = $base | path dirname

    if not ($dir | path exists) { return [] }

    # listed, never globbed: a path with [ ] * ? { would match nothing
    ls --all --full-paths $dir | where type != dir | get name
    | where ($it | str starts-with $"($base).") and ($it | str substring ($base | str length).. | $in =~ $"^($STAMP)") | sort
}

# The original of a file dot edits in place, copied under preserved/ the first time only.
export def preserve-once [path: path]: nothing -> nothing {
    if (path-kind $path) == "" or (preserve-copies $path | is-not-empty) { return }
    preserve-aside --copy $path | ignore
    assert (preserve-copies $path | is-not-empty) $"preserve-once: ($path) would be preserved again on the next edit"
}

# Every preserved copy with its stamp, read from the name since mv keeps the original mtime.
def preserve-entries []: nothing -> table<stamp: string, path: string> {
    if not (preserve-dir | path exists) { return [] }
    ^find (preserve-dir) -mindepth 1 -regextype posix-extended -regex '.*\.[0-9]{14}(\.[0-9]+)?' -prune -print
    | lines | each {|path| {stamp: ($path | parse --regex $STAMP | get 0.capture0), path: $path} } | sort-by stamp path
}

export def preserve-report []: nothing -> string {
    let entries = preserve-entries
    if ($entries | is-empty) { return $"preserved: none in (preserve-dir)" }
    let oldest = $entries | first
    let day = $oldest.stamp | str substring 0..7 | into datetime --format "%Y%m%d" | format date "%Y-%m-%d"
    let original = $oldest.path | str replace (preserve-dir) "" | str replace --regex $STAMP ""
    assert ($original | str starts-with "/") $"preserve-report: ($oldest.path) was preserved from ($original)"

    $"preserved: ($entries | length) in (preserve-dir), (du (preserve-dir) | get 0.physical), oldest ($day) ($original)"
}

export def preserve-prune [days: int]: nothing -> nothing {
    let cutoff = (clock-now) - ($days * 1day) | format date $STAMP_FORMAT
    let old = preserve-entries | where stamp < $cutoff

    if ($old | is-empty) { log-info $"nothing in (preserve-dir) is older than ($days) days"; return }
    let outside = $old.path | where not ($it | str starts-with $"(preserve-dir)/")
    assert ($outside | is-empty) $"preserve-prune: would delete ($outside | str join ' ')"
    log-warn $"preserved more than ($days) days ago, to delete:\n  ($old.path | str join "\n  ")"
    if not (tty-confirm $"preserve: delete these ($old | length)?") { return }
    $old.path | each { rm --recursive --force $in } | ignore
    assert ($old.path | all { (path-kind $in) == "" }) $"preserve-prune: a copy of ($old | length) is still there"
    ^find (preserve-dir) -mindepth 1 -type d -empty -delete
}

# Asks via /dev/tty: stdin may carry the secrets tar and stderr is captured under sync.
export def tty-confirm [question: string]: nothing -> bool {
    assert ($question != "") "tty-confirm: nothing to ask"
    if ($env.DOTFILES_UNATTENDED? | is-not-empty) {
        log-warn "unattended, nothing done"
        return false
    }

    let ask = 'exec 3<>/dev/tty 2>/dev/null || exit 1; printf "%s [y/N] " "$1" >&3; read -r a <&3 && printf %s "$a"'
    let asked = ^bash -c $ask confirm $question | complete
    if $asked.exit_code != 0 { log-warn $"($question) no terminal to ask on, nothing done" }
    ($asked.stdout | str trim | str lowercase) in ["y" "yes"]
}
