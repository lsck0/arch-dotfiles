#!/usr/bin/env -S nu --no-config-file
# hyprlock if preferred, then quickshell, then hyprlock; a locker not holding the compositor's lock is no lock

use std/assert

const DPMS = path self dpms.nu
# As before_sleep_cmd the run must fit logind's InhibitDelayMaxSec or it suspends unlocked; worst case about 6 s.
const INHIBIT_DELAY_MAX = 15sec
const LOCK_POLL_TRIES = 10
const LOCK_POLL_INTERVAL = 100ms
const IPC_TIMEOUT = "1s"
const GPG_TIMEOUT = "1s"

def running [name: string]: nothing -> bool {
    assert (($name | str length) <= 15) $"lock: pgrep -x never finds ($name), a comm ends at 15 bytes"
    assert ($name =~ '^[a-z]+$') $"lock: pgrep reads ($name) as a pattern"
    (^pgrep -x $name -u $env.USER | complete).exit_code == 0
}

def locked []: nothing -> bool {
    try { ^hyprctl -j locked | from json | get locked } catch { false }
}

# As a before_sleep_cmd barrier: keeps the freeze from racing the lock handshake, which aborts quickshell.
def granted []: nothing -> bool {
    for _ in 1..$LOCK_POLL_TRIES {
        if (locked) { return true }
        sleep $LOCK_POLL_INTERVAL
    }
    false
}

def hyprlock-take []: nothing -> bool {
    if (which hyprlock | is-empty) { return false }
    # a leftover one that never got the lock would refuse the new one
    ^pkill -x -u $env.USER hyprlock | complete | ignore
    ^setsid -f hyprlock --grace 0 --immediate-render o+e> /dev/null
    granted
}

def lock-take []: nothing -> bool {
    let config = $env.XDG_CONFIG_HOME? | default ($nu.home-dir | path join .config)
    # desktop/hyprland's lock_screen option, written beside this script's config
    let preferred = try { open --raw ($config | path join hypr locker) | str trim } catch { "quickshell" }

    if $preferred == "hyprlock" and (hyprlock-take) { return true }
    if (which quickshell | is-not-empty) and (running quickshell) {
        let asked = ^timeout $IPC_TIMEOUT quickshell ipc -p ($config | path join quickshell) call lock lock | complete | get stdout | str trim
        if $asked == "ok" and (granted) { return true }
    }
    hyprlock-take
}

# Every output already powered off (the bar's screens-off or the idle listener): taking the lock wakes them.
def outputs-dark []: nothing -> bool {
    let outputs = try { ^hyprctl monitors -j | from json } catch { [] }
    ($outputs | is-not-empty) and ($outputs | all { $in.dpmsStatus? == false })
}

def main [] {
    if (locked) { return }
    # constants alone, true for every run of this file or for none: nothing the machine does may stop the lock here
    assert ($IPC_TIMEOUT =~ '^\d+s$') $"lock: timeout reads no seconds in ($IPC_TIMEOUT)"
    assert ($GPG_TIMEOUT =~ '^\d+s$') $"lock: timeout reads no seconds in ($GPG_TIMEOUT)"
    let ipc = $"($IPC_TIMEOUT)ec" | into duration
    let gpg = $"($GPG_TIMEOUT)ec" | into duration
    let poll = $LOCK_POLL_INTERVAL * $LOCK_POLL_TRIES

    assert ($LOCK_POLL_INTERVAL >= 50ms) $"lock: asking hyprctl every ($LOCK_POLL_INTERVAL) is a busy loop"
    assert ($poll >= 500ms) $"lock: ($poll) is short for a locker to start"
    assert ($poll <= 2sec) $"lock: the fallback waits ($poll) for a locker that does not come"
    assert ($ipc > 0sec) "lock: 0 lets the shell's call hang for good"
    assert ($ipc <= 2sec) $"lock: a hung shell keeps the screen open for ($ipc)"
    assert ($gpg > 0sec) "lock: 0 lets gpg-agent hang for good"
    assert ($gpg <= 2sec) $"lock: a hung gpg-agent takes ($gpg) of the time before a suspend"
    # hyprlock, quickshell and hyprlock again, each polled to the end
    assert ($poll * 3 + $ipc + $gpg < $INHIBIT_DELAY_MAX) "lock: the machine can sleep before the lock holds"

    let dark = outputs-dark
    let taken = lock-take
    # core/gnupg caches a passphrase for a working day; every lock and suspend ends that here
    if (which gpg-connect-agent | is-not-empty) {
        ^timeout $GPG_TIMEOUT gpg-connect-agent --no-autostart reloadagent /bye | complete | ignore
    }

    if $taken {
        if $dark {
            assert ($DPMS | path exists) $"lock: locked, but ($DPMS) is missing and the screens stay on"
            ^$DPMS off | complete | ignore
        }
        return
    }

    ^notify-send -u critical "Screen not locked" "quickshell and hyprlock both failed to take the lock" | complete | ignore
    assert ($DPMS | path exists) $"lock: not locked, and ($DPMS) is missing to darken the screens"
    ^$DPMS off | complete | ignore
    exit 1
}
