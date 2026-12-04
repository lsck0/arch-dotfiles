#!/usr/bin/env -S nu --no-config-file

use ../../../../../scripts/lib/state.nu [xdg process-running]

const UNMAP = path self ../spicetify-unmap-classes.nu
const RELOAD = path self ../spotify-reload.nu
const SPOTIFY_SYSTEM = "/opt/spotify"
const PACMAN_LOCK = "/var/lib/pacman/db.lck"
const PACMAN_WAIT_SECONDS = 300
const EXIT_WAIT_SECONDS = 10

def patched-dir []: nothing -> path { xdg data spotify-patched }

def logged-in []: nothing -> bool {
    let prefs = xdg config spotify prefs
    ($prefs | path exists) and (open --raw $prefs | lines | any { str starts-with autologin.username })
}

# What the patched copy was made from: the package, its xpui.spa and the extension list spicetify injects.
def source-text []: nothing -> string {
    let spa = $SPOTIFY_SYSTEM | path join Apps xpui.spa
    let mtime = if ($spa | path exists) { ^stat -c %Y $spa | str trim } else { "" }
    $"(^pacman -Q spotify | str trim) ($mtime) (^spicetify config extensions | str trim | lines | str join '|')"
}

def applied []: nothing -> bool {
    let apps = patched-dir | path join Apps
    not ($apps | path join xpui.spa | path exists) and ($apps | path join xpui | path exists)
}

# Whether a run would patch anything: logged in, and the copy stale, unapplied or not the one spicetify points at.
export def apply-pending []: nothing -> bool {
    if not (logged-in) { return false }
    let stamp = patched-dir | path join .dotfiles-source
    let ini = xdg config spicetify config-xpui.ini
    let path = if ($ini | path exists) { open --raw $ini | parse --regex '(?m)^spotify_path\s*=\s*(?<v>.*?)\s*$' | get --optional 0.v }
    not (applied) or $path != (patched-dir) or not ($stamp | path exists) or (open --raw $stamp | str trim) != (source-text)
}

def main []: nothing -> nothing {
    if not (logged-in) { return }
    # the xpui.spa trigger fires mid-transaction: wait for pacman to finish
    for _ in 1..$PACMAN_WAIT_SECONDS {
        if not ($PACMAN_LOCK | path exists) { break }
        sleep 1sec
    }
    if ($PACMAN_LOCK | path exists) {
        print --stderr $"spicetify-apply: pacman still busy after ($PACMAN_WAIT_SECONDS)s"
        exit 1
    }
    let lock = xdg runtime spicetify-apply.lock
    ^flock $lock $nu.current-exe --no-config-file $env.CURRENT_FILE locked
}

def "main locked" []: nothing -> nothing {
    let dir = patched-dir
    let apps = $dir | path join Apps
    let stamp = $dir | path join .dotfiles-source
    # spicetify injects extensions only into a fresh copy: a changed list rebuilds it
    let source = source-text
    if not ($stamp | path exists) or (open --raw $stamp | str trim) != $source {
        rm --recursive --force $dir
        mkdir ($dir | path dirname)
        ^cp -a --reflink=auto $SPOTIFY_SYSTEM $dir
        ^chmod -R u+w $dir
        $"($source)\n" | save --force $stamp
    }
    ^spicetify config spotify_path $dir o> /dev/null
    if (applied) { return }
    # -n: spicetify's restart would start the copy outside spotify-launch.nu's apparmor profile
    try { ^spicetify -n apply } catch { ^spicetify -n backup apply }
    ^spicetify -n enable-devtools
    ^$UNMAP ($apps | path join xpui)
    if (stock-running) { restart } else { ^$RELOAD --page }
}

# A spotify started before the first patch runs the stock binary, which a page reload cannot patch.
def stock-running []: nothing -> bool {
    ^pgrep -x spotify | lines | any {|pid|
        (try { ^readlink $"/proc/($pid)/exe" | str trim } catch { "" }) | str starts-with $"($SPOTIFY_SYSTEM)/"
    }
}

# Restarts it via its desktop entry as a uwsm service, not a scope, so spotify outlives this hook's unit.
def restart []: nothing -> nothing {
    # only the browser: a TERM to its zygote, gpu and renderer children too trips a CEF check that dumps core
    let browsers = ^ps -C spotify -o pid=,args= | lines | where $it !~ ' --type=' | each { str trim | split row ' ' | first }
    if ($browsers | is-not-empty) { ^kill -TERM ...$browsers }
    for _ in 1..$EXIT_WAIT_SECONDS {
        if not (process-running spotify) { break }
        sleep 1sec
    }
    if (process-running spotify) {
        print --stderr $"spicetify-apply: spotify still running ($EXIT_WAIT_SECONDS)s after TERM, not restarted"
        exit 1
    }
    ^uwsm app -t service -S both -- spotify.desktop
}
