#!/usr/bin/env -S nu --no-config-file
# a sleep inhibitor while media plays, a microphone records or an ssh login session is open; dim and lock still happen

use std/assert

# logind signals no session going to closing (its login gone, a process left behind), so an open one is re-read
const SSH_RECHECK = 60sec
# a session coming or going, and gdbus's line once it listens, which starts the first check
const SESSION_EVENT = 'SessionNew|SessionRemoved|is owned by'
const ENDED = "ended"
const TIMEOUT = "timeout"
# a source's own events: a stream starting or stopping moves its state
const SOURCE_EVENT = "on source #"
# a microphone, real or a filter's virtual one; a sink's monitor is an Audio/Sink
const MIC_CLASS = "Audio/Source"
const MIC_STATE = "RUNNING"

# Logind sessions, not sockets on the port: a preauth connection is no session, a closing one no longer counts.
def ssh-session-open []: nothing -> bool {
    ^loginctl list-sessions --no-legend | lines | each { str trim | split row --regex '\s+' | first } | any {|id|
        # a short login is often gone again before its show-session, which loginctl logs as an error
        let shown = ^loginctl show-session $id -p Service -p State | complete
        if $shown.exit_code != 0 { return false }
        let props = $shown.stdout | lines | parse "{key}={value}" | transpose -r -d
        $props.Service? == sshd and $props.State? != closing
    }
}

# Whether a microphone records, from `pactl -f json list sources`.
export def mic-recording []: list<record> -> bool {
    any {|source|
        ($source.properties?."media.class"? | default "" | str starts-with $MIC_CLASS) and $source.state? == $MIC_STATE
    }
}

# Holds the inhibitor while `wanted` says so, asked on each `events` line and, only while held, every `recheck`.
def guard [who: string, why: string, events: closure, wanted: closure, --recheck: duration] {
    assert ($who =~ '^\S+$') $"sleep-guard: ($who) is no name for systemd-inhibit's list"
    assert ($why | is-not-empty) $"sleep-guard: ($who) gives no reason for holding sleep"
    assert ($recheck == null or $recheck > 0sec) $"sleep-guard: ($who) would re-read without a pause: ($recheck)"
    assert ($TIMEOUT != $ENDED) "sleep-guard: a recheck would read as the end of the events"

    job spawn {
        do $events | each { job send 0 } | ignore
        $ENDED | job send 0
    }

    mut holder: any = null

    loop {
        let message = if $holder == null or $recheck == null { job recv } else { try { job recv --timeout $recheck } catch { $TIMEOUT } }
        assert equal ($message | describe) string $"sleep-guard: ($who) reads events line by line"
        if $message == $ENDED { break }

        let hold = do $wanted
        assert equal ($hold | describe) bool $"sleep-guard: ($who) answers no yes or no"

        if $hold {
            if $holder == null {
                $holder = job spawn { ^systemd-inhibit --what=sleep --mode=block $"--who=($who)" $"--why=($why)" sleep infinity }
            }
        } else if $holder != null {
            job kill $holder
            assert ($holder not-in (job list).id) $"sleep-guard: ($who) released, its inhibitor ($holder) runs on"
            $holder = null
        }
        assert equal ($holder != null) $hold $"sleep-guard: ($who) holds the wrong way round"
    }

    # a failure, so Restart=on-failure brings the guard back
    error make {msg: $"($who) guard: its event stream ended"}
}

# every change re-reads all players, so one paused player cannot release another's hold
def "main media" [] {
    (guard media "media playing" { ^playerctl --all-players --follow status e> /dev/null | lines }
        { ^playerctl --all-players status | complete | get stdout | lines | any { $in == Playing } })
}

# the capture stands for a call (Chromium asks PowerManagement, unserved here); pactl is silent on connect: prepend
def "main mic" [] {
    assert ("Audio/Source/Virtual" | str starts-with $MIC_CLASS) "sleep-guard: a filter's virtual microphone counts too"
    # a source output is a recording client, its source changes state with it
    assert ("Event 'new' on source-output #7" !~ $SOURCE_EVENT) "sleep-guard: every client event re-reads the sources"
    assert ("Event 'change' on source #7" =~ $SOURCE_EVENT) "sleep-guard: no source event re-reads the sources"
    (guard mic "microphone recording" { ^pactl subscribe | lines | where {|line| $line | str contains $SOURCE_EVENT } | prepend "" }
        { ^pactl -f json list sources | complete | get stdout | try { from json } catch { null } | default [] | mic-recording })
}

def "main ssh" [] {
    assert ("The name org.freedesktop.login1 is owned by :1.4" =~ $SESSION_EVENT) "sleep-guard: nothing starts the first check"
    assert ("org.freedesktop.login1.Manager.SessionRemoved ('4'," =~ $SESSION_EVENT) "sleep-guard: a logout re-reads nothing"
    (guard sshd "ssh session" { ^gdbus monitor --system --dest org.freedesktop.login1 | lines | where $it =~ $SESSION_EVENT }
        { ssh-session-open } --recheck $SSH_RECHECK)
}

def main []: nothing -> nothing {
    print --stderr "usage: sleep-guard media|mic|ssh"
    exit 2
}
