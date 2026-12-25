#!/usr/bin/env -S nu --no-config-file
# restarts quickshell.service; `prepare` is the unit's ExecStartPre

const HERE = path self | path expand | path dirname
use ($HERE | path join scripts lib shell.nu) [SHELL_CONFIG]

const UNIT = "quickshell.service"
const QSB_FALLBACK = "/usr/lib/qt6/bin/qsb"
const SETTLE = 300ms

def pgid-of [pid: int]: nothing -> any {
    let stat = $"/proc/($pid)/stat"
    if ($stat | path exists) { open --raw $stat | str replace -r '^.*\) ' '' | split row " " | get 2 | into int }
}

def main [] {
    ^systemctl --user reset-failed $UNIT | complete
    exec systemctl --user restart $UNIT
}

def "main prepare" [] {
    let config = $SHELL_CONFIG

    # a stray instance draws a second bar; kill its group since quickshell does not reap helpers, sparing hyprland's
    let spared = [(pgid-of $nu.pid) (^pgrep -xo Hyprland | complete | get stdout | str trim | if $in != "" { pgid-of ($in | into int) })]
    let config_rx = $config | str replace --all --regex '([.^$*+?()\[\]{}|\\])' '\$1'
    let pids = ^pgrep -u $env.USER -f $"^\([^ ]*/\)?\(quickshell|qs\)\( -[^ ]+\)* -p ($config_rx)\( |$\)" | complete | get stdout | lines

    for pid in ($pids | into int) {
        let pgid = pgid-of $pid
        if $pgid != null and $pgid not-in $spared { ^kill -9 -- $"-($pgid)" | complete } else { ^kill -9 $pid | complete }
    }

    let qsb = which qsb | get path.0? | default (if ($QSB_FALLBACK | path exists) { $QSB_FALLBACK })
    if $qsb != null {
        for frag in (glob $"($config)/shaders/*.frag") {
            let baked = $"($frag).qsb"
            if ($baked | path exists) and (ls $baked | get 0.modified) > (ls $frag | get 0.modified) { continue }
            try { ^$qsb --qt6 -o $baked $frag } catch { print -e $"qsb failed: ($frag)" }
        }
    } else { print -e "qsb is missing (qt6-shadertools): the shaders stay as last baked" }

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
