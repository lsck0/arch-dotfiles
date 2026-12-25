#!/usr/bin/env -S nu --no-config-file
# offload consent, login half: each pending request as a notification; no answer within its wait is a deny

use std/assert
const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join configs programming offload scripts worker.nu) [
    ANSWER_DIR CONSENT_DIR CONSENT_WAIT CONSENT_WINDOW DEVICE TRUST_DIR consent-decide state-at save-atomic
]

const GLYPH = "\u{f0c2e}"

def answer-file [device: string]: nothing -> path {
    assert ($device =~ $DEVICE) $"answer-file: ($device) is no device name"
    assert ($ANSWER_DIR != $CONSENT_DIR) "answer-file: any account could answer its own request"
    state-at $ANSWER_DIR | path join $"($device).nuon"
}

def trust-file [device: string]: nothing -> path {
    if not ($device =~ $DEVICE) { error make {msg: $"($device) is no device name"} }
    assert ($TRUST_DIR != $ANSWER_DIR) "trust-file: an answer would count as trust"
    assert ($TRUST_DIR != $CONSENT_DIR) "trust-file: any account can write a request, and each would count as trust"
    state-at $TRUST_DIR | path join $"($device).nuon"
}

# Whether a request file ({device, verb, user, nonce, time}) is one, from its owner, still waiting and not answered yet.
export def request-pending [request: any, owner: string, answer: any, now: datetime]: nothing -> bool {
    assert ($owner != "") "request-pending: a request file without an owner"
    if ($request | describe) !~ '^record' or not ($request.device? | default "" | into string) =~ $DEVICE { return false }
    # the dir is open to every account: the user shown is the file's owner, never a name a request claims
    if $request.user? != $owner or ([$request.verb? $request.nonce?] | any { ($in | describe) != string }) { return false }
    let time = try { $request.time | into datetime } catch { return false }
    if $now - $time > $CONSENT_WAIT or $time > $now { return false }
    not (($answer | describe) =~ '^record' and $answer.nonce? == $request.nonce?)
}

# The answer a notification action stands for; "always" also trusts the device.
export def action-answer [action: string]: nothing -> record<answer: string, trust: bool> {
    assert equal ($action | str trim) $action "action-answer: an untrimmed action would read as a deny"
    match $action {
        "once" => {answer: once, trust: false}
        "always" => {answer: once, trust: true}
        _ => {answer: deny, trust: false}
    }
}

export def trust-list []: nothing -> list<record> {
    let dir = state-at $TRUST_DIR
    if not ($dir | path exists) { return [] }
    assert ($dir !~ '[*?{\[]') $"trust-list: ($dir) reads as a pattern in the glob"
    glob $"($dir)/*.nuon" | each {|f| try { open $f } catch { null } } | compact
    | where { ($in.device? | default "" | into string) =~ $DEVICE } | sort-by device
}

export def trust-revoke [device: string]: nothing -> nothing {
    let files = [(trust-file $device) (answer-file $device)]
    rm --force ...$files
    let left = $files | where { path exists }
    assert ($left | is-empty) $"trust-revoke: ($device) may still offload, ($left) is there"
}

def ask [request: record]: nothing -> nothing {
    let wait_s = $CONSENT_WAIT / 1sec | into int
    assert ($wait_s > 0) "ask: timeout takes 0 as no limit"
    assert ($CONSENT_WAIT < $CONSENT_WINDOW) $"ask: an answer after ($CONSENT_WAIT) would be stale already"
    assert ($request.device =~ $DEVICE) $"ask: ($request.device) is no device name"
    assert ($request.user != "") "ask: the question would name no account"
    for field in [nonce verb] {
        assert equal ($request | get $field | describe) string $"ask: request-pending let a ($field) through that is no string"
    }
    assert equal ($GLYPH | str length --grapheme-clusters) 1 "ask: the glyph hint is one character"

    let action = do {
        # a request's verb is its writer's to choose: past the --, none is read as an option
        (^timeout $wait_s notify-send -a Offload -u critical -t ($wait_s * 1000)
            -h $"string:lsck0-glyph:($GLYPH)" -A "once=Allow once" -A "always=Always allow this device" -A "deny=Deny"
            -- $"($request.device) wants to offload work" $"($request.verb) as ($request.user)")
    } | complete | get stdout | str trim

    let decided = action-answer $action
    let answer = {nonce: $request.nonce, answer: $decided.answer, time: (date now)}
    let taken = consent-decide false $answer $request.nonce (date now)
    assert ($taken != "ask") $"ask: the worker takes ($decided.answer) for no answer"
    assert (not $decided.trust or $taken == "allow") $"ask: ($action) trusts a device it denies"

    if $decided.trust { {device: $request.device, since: (date now)} | to nuon | save-atomic (trust-file $request.device) }

    $answer | to nuon | save-atomic (answer-file $request.device)
}

# Until no request waits: one arriving while a notification is open is seen on the next pass.
def "main ask" []: nothing -> nothing {
    let dir = state-at $CONSENT_DIR
    assert ($dir !~ '[*?{\[]') $"consent: ($dir) reads as a pattern in the glob"
    loop {
        let pending = glob $"($dir)/*.nuon" | each {|f|
            let request = try { open $f } catch { null }
            let answer = try { open (answer-file $request.device) } catch { null }
            if (request-pending $request (ls --long $f | get 0.user) $answer (date now)) { $request }
        } | compact

        if ($pending | is-empty) { return }
        for request in $pending { ask $request }
    }
}

def main []: nothing -> nothing {
    print --stderr "usage: consent.nu ask"
    exit 2
}
