#!/usr/bin/env -S nu --no-config-file
# restarts quickshell.service; `prepare` is the unit's ExecStartPre

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join scripts lib shell.nu) [SHELL_CONFIG]

const UNIT = "quickshell.service"
const QSB_FALLBACK = "/usr/lib/qt6/bin/qsb"
const SETTLE = 300ms

def pgid-of [pid: int]: nothing -> any {
    assert ($pid > 0) $"pgid-of: ($pid) is no process"
    let stat = $"/proc/($pid)/stat"
    if not ($stat | path exists) { return null }

    let group = open --raw $stat | str replace -r '^.*\) ' '' | split row " " | get 2 | into int
    assert ($group >= 0) $"pgid-of: process ($pid) in group ($group)"
    $group
}

def main [] {
    ^systemctl --user reset-failed $UNIT | complete
    exec systemctl --user restart $UNIT
}

def "main prepare" [] {
    let config = $SHELL_CONFIG
    assert ($config | str starts-with "/") $"restart: the config dir ($config) is not absolute, pgrep would match other shells"
    assert ($env.XDG_RUNTIME_DIR? | is-not-empty) "restart: XDG_RUNTIME_DIR is unset, dead instances would stay"

    # a stray instance draws a second bar; kill its group since quickshell does not reap helpers, sparing hyprland's
    let spared = [(pgid-of $nu.pid) (^pgrep -xo Hyprland | complete | get stdout | str trim | if $in != "" { pgid-of ($in | into int) })]
    let config_rx = $config | str replace --all --regex '([.^$*+?()\[\]{}|\\])' '\$1'
    let pids = ^pgrep -u $env.USER -f $"^\([^ ]*/\)?\(quickshell|qs\)\( -[^ ]+\)* -p ($config_rx)\( |$\)" | complete | get stdout | lines

    let strays = $pids | into int | each {|pid| {pid: $pid, pgid: (pgid-of $pid)} }
    assert ($nu.pid not-in $strays.pid) "restart: this script counts as a stray shell"
    # kill reads group 1 as every process and 0 as the caller's own
    assert ($strays | all {|s| $s.pgid == null or $s.pgid > 1 }) $"restart: a stray shell in group 0 or 1: ($strays | to nuon)"

    for stray in $strays {
        if $stray.pgid != null and $stray.pgid not-in $spared { ^kill -9 -- $"-($stray.pgid)" | complete } else { ^kill -9 $stray.pid | complete }
    }

    let qsb = which qsb | get path.0? | default (if ($QSB_FALLBACK | path exists) { $QSB_FALLBACK })
    if $qsb != null {
        for frag in (glob $"($config)/shaders/*.frag") {
            let baked = $"($frag).qsb"
            if ($baked | path exists) and (ls $baked | get 0.modified) > (ls $frag | get 0.modified) { continue }
            try { ^$qsb --qt6 -o $baked $frag } catch { print --stderr $"qsb failed: ($frag)" }
        }
    } else { print --stderr "qsb is missing (qt6-shadertools): the shaders stay as last baked" }

    # only a killed instance needs time to drop its layers
    if ($pids | is-not-empty) { sleep $SETTLE }

    # each instance keeps its whole debug log in RAM until logout, so only this config's last one stays, for reading
    # after a crash; a test or headless shell's dead instances, killed rather than quit, all go
    let run = $env.XDG_RUNTIME_DIR | path join quickshell
    # with none to list, quickshell prints "No running instances." even under --json, which from json reads as a string
    let instances = {|flags|
        let parsed = try { ^quickshell list --all --json ...$flags | complete | get stdout | from json } catch { null }
        if ($parsed | describe) =~ '^(list|table)' { $parsed } else { [] }
    }
    # every instance before the live ones: a shell started between the two lists is in neither, never swept running
    let listed = do $instances [--show-dead]
    let live = do $instances [] | get id
    let dead = $listed | where id not-in $live
    let kept = $dead | where ($it.config_path | path dirname) == $config | sort-by launch_time | last 1 | get id
    let dead = $dead | where id not-in $kept

    for instance in $dead {
        rm -rf ($run | path join by-id $instance.id) ($run | path join by-shell $instance.shell_id $instance.id)
        let pid_link = $run | path join by-pid ($instance.pid | into string)
        if ($pid_link | path type) == symlink and (^readlink $pid_link | str ends-with $"/($instance.id)") { rm -f $pid_link }
    }
}
