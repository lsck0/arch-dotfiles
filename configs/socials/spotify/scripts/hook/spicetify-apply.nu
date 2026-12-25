#!/usr/bin/env -S nu --no-config-file

use std/assert
use ../../../../../scripts/lib/state.nu [xdg]
use ../../../../../scripts/lib/proc.nu [wait-until cef-relaunch]

const UNMAP = path self ../spicetify-unmap-classes.nu
const RELOAD = path self ../spotify-reload.nu
const SPOTIFY_SYSTEM = "/opt/spotify"
const PACMAN_LOCK = "/var/lib/pacman/db.lck"
const PACMAN_WAIT = 300sec
const EXIT_WAIT = 10sec
const STAMP = ".dotfiles-source"

def patched-dir []: nothing -> path {
    let dir = xdg data spotify-patched
    assert ($dir != $SPOTIFY_SYSTEM) $"spicetify-apply: ($dir) is the package's own dir, a rebuild deletes it"
    assert (($dir | path basename) == "spotify-patched") $"spicetify-apply: a rebuild would delete ($dir)"
    $dir
}

def logged-in []: nothing -> bool {
    let prefs = xdg config spotify prefs
    ($prefs | path exists) and (open --raw $prefs | lines | any { str starts-with autologin.username })
}

# What the patched copy was made from: the package, its xpui.spa and the extension list spicetify injects.
def source-text []: nothing -> string {
    let spa = $SPOTIFY_SYSTEM | path join Apps xpui.spa
    let mtime = if ($spa | path exists) { ^stat -c %Y $spa | str trim } else { "" }
    let extensions = ^spicetify config extensions | str trim | lines
    assert ($extensions | all { $in !~ '\|' }) $"spicetify-apply: a name with the list's own separator in it: ($extensions | to nuon)"
    let source = $"(^pacman -Q spotify | str trim) ($mtime) ($extensions | str join '|')"
    assert ($mtime =~ '^\d*$') $"spicetify-apply: ($spa) changed at no time: ($mtime)"
    assert (($source | lines | length) == 1) $"spicetify-apply: the stamp is one line: ($source | to nuon)"
    assert ($source | str starts-with "spotify ") $"spicetify-apply: the stamp names no spotify version: ($source)"
    $source
}

# Whether the patched copy was made from anything but source, or has no stamp yet.
def stamp-stale [source: string]: nothing -> bool {
    assert ($source | is-not-empty) "spicetify-apply: an empty source matches an empty stamp"
    assert ($source == ($source | str trim)) $"spicetify-apply: a stamp is read trimmed, this source never matches: ($source | to nuon)"
    let stamp = patched-dir | path join $STAMP
    not ($stamp | path exists) or (open --raw $stamp | str trim) != $source
}

# Whether spicetify patched the copy: its xpui unpacked in place of the stock xpui.spa.
export def applied []: nothing -> bool {
    let apps = patched-dir | path join Apps
    not ($apps | path join xpui.spa | path exists) and ($apps | path join xpui | path exists)
}

# Whether a run would patch anything: logged in, and the copy stale, unapplied or not the one spicetify points at.
export def apply-pending []: nothing -> bool {
    if not (logged-in) { return false }
    let ini = xdg config spicetify config-xpui.ini
    let path = if ($ini | path exists) { open --raw $ini | parse --regex '(?m)^spotify_path\s*=\s*(?<v>.*?)\s*$' | get --optional 0.v }

    not (applied) or $path != (patched-dir) or (stamp-stale (source-text))
}

def main []: nothing -> nothing {
    assert ($UNMAP | path exists) $"spicetify-apply: ($UNMAP) is gone, the patched classes would stay renamed"
    assert ($RELOAD | path exists) $"spicetify-apply: ($RELOAD) is gone, a running spotify would keep the old patch"
    if not (logged-in) { return }

    # the xpui.spa trigger fires mid-transaction: wait for pacman to finish
    if not (wait-until $PACMAN_WAIT 1sec { not ($PACMAN_LOCK | path exists) }) {
        print --stderr $"spicetify-apply: pacman still busy after ($PACMAN_WAIT)"
        exit 1
    }

    let lock = xdg runtime spicetify-apply.lock
    assert ($env.CURRENT_FILE | path exists) $"spicetify-apply: ($env.CURRENT_FILE) is gone, the locked half would not start"
    assert ($lock | path dirname | path exists) $"spicetify-apply: no dir for the lock ($lock)"
    ^flock $lock $nu.current-exe --no-config-file $env.CURRENT_FILE locked
}

def "main locked" []: nothing -> nothing {
    let dir = patched-dir
    let apps = $dir | path join Apps
    # spicetify injects extensions only into a fresh copy: a changed list rebuilds it
    let source = source-text
    assert (not ($SPOTIFY_SYSTEM | str starts-with $dir)) $"spicetify-apply: deleting ($dir) would take ($SPOTIFY_SYSTEM) with it"

    if (stamp-stale $source) {
        if not ($SPOTIFY_SYSTEM | path join spotify | path exists) {
            error make {msg: $"spicetify-apply: ($SPOTIFY_SYSTEM) has no spotify to copy, the old copy in ($dir) stays"}
        }

        rm --recursive --force $dir
        mkdir ($dir | path dirname)
        ^cp -a --reflink=auto $SPOTIFY_SYSTEM $dir
        ^chmod -R u+w $dir
        assert ($dir | path join spotify | path exists) $"spicetify-apply: ($dir) has no spotify for spotify-launch.nu to start"

        $"($source)\n" | save --force ($dir | path join $STAMP)
        assert (not (stamp-stale $source)) $"spicetify-apply: the stamp in ($dir) does not read back, every run would rebuild the copy"
    }

    ^spicetify config spotify_path $dir o> /dev/null
    if (applied) { return }
    # -n: spicetify's restart would start the copy outside spotify-launch.nu's apparmor profile
    try { ^spicetify -n apply } catch { ^spicetify -n backup apply }
    if not (applied) { error make {msg: $"spicetify-apply: spicetify reported success and ($apps) is not patched"} }
    ^spicetify -n enable-devtools
    ^$UNMAP ($apps | path join xpui)
    if (stock-running) { restart } else { ^$RELOAD --page }
}

# A spotify started before the first patch runs the stock binary, which a page reload cannot patch.
def stock-running []: nothing -> bool {
    assert (not ($SPOTIFY_SYSTEM | str ends-with "/")) $"spicetify-apply: ($SPOTIFY_SYSTEM) with a slash after it matches no process"
    ^pgrep -x spotify | lines | any {|pid|
        (try { ^readlink $"/proc/($pid)/exe" | str trim } catch { "" }) | str starts-with $"($SPOTIFY_SYSTEM)/"
    }
}

# Restarts it via its desktop entry as a uwsm service, not a scope, so spotify outlives this hook's unit.
def restart []: nothing -> nothing {
    let browsers = ^ps -C spotify -o pid=,args= | lines | where $it !~ ' --type=' | each { str trim | split row ' ' | first }
    assert ($browsers | all { $in =~ '^\d+$' }) $"spicetify-apply: no pids to stop: ($browsers | to nuon)"
    assert (($browsers | uniq | length) == ($browsers | length)) $"spicetify-apply: a pid is listed twice: ($browsers | to nuon)"
    cef-relaunch spotify $browsers [uwsm app -t service -S both -- spotify.desktop] $EXIT_WAIT
}
