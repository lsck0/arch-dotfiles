#!/usr/bin/env -S nu --no-config-file
# Pure records in, actions and state records out; a restored original and a truncated record are in sim.test.nu.
use converge.nu [plan-module json-claims state-write state-write-ahead state-read state-path ask-batch apply-module observe]
use module.nu [file-text json-merge json-set exec step unit-enable root-decides]
use ledger.nu [ledger-diff ledger-remove ledger-get ledger-set]
use state.nu [nu-bin recorded-hashes]
use std/assert

const ID = "test/converge"
const TARGET = "/nonexistent/dot-test/file"
const REPO = "/nonexistent/dot-test/repo"
const CONTENT = "one\n"
const CONTENT_OTHER = "two\n"

def sha [text: string]: nothing -> string { $text | hash sha256 }

def seen-file [hash: string, mode: string = "644"]: nothing -> record {
    {paths: {$TARGET: {target: $TARGET, type: file, hash: $hash, link: null, mode: $mode}}, units: {}}
}

def seen-none []: nothing -> record {
    {paths: {$TARGET: {target: $TARGET, type: "", hash: null, link: null, mode: null}}, units: {}}
}

def plan-one [decls: list<record>, prev: list<record>, seen: record, recorded: record, force: bool]: nothing -> record {
    plan-module $ID $decls {prev: $prev, seen: $seen, recorded: $recorded, repo: $REPO, force: $force} | first
}

def file-cases []: nothing -> nothing {
    let want = sha $CONTENT
    let other = sha $CONTENT_OTHER
    let decl = file-text $TARGET $CONTENT
    let generated = file-text $TARGET $CONTENT --generated
    let owned = [{kind: file, target: $TARGET, hash: $want}]
    let owned_other = [{kind: file, target: $TARGET, hash: $other}]

    let cases = [
        [name decl prev seen force kind];
        [missing $decl [] (seen-none) false create]
        ["same content, recorded" $decl $owned (seen-file $want) false skip]
        ["same content, unrecorded" $decl [] (seen-file $want) false record]
        ["mode changed" $decl $owned (seen-file $want "600") false update]
        ["mode with leading zero" $decl $owned (seen-file $want "0644") false skip]
        ["changed in the module" $decl $owned_other (seen-file $other) false update]
        ["not the dotfiles' own" $decl [] (seen-file $other) false update]
        [drift $decl $owned (seen-file $other) false drift]
        ["drift, forced" $decl $owned (seen-file $other) true update]
        ["generated drift" $generated $owned (seen-file $other) false update]
        ["generated, not the dotfiles' own" $generated [] (seen-file $other) false update]
    ]

    for c in $cases {
        let a = plan-one [$c.decl] $c.prev $c.seen {} $c.force
        assert equal $a.kind $c.kind $"file ($c.name): planned ($a.kind) \(($a.reason)\), wants ($c.kind)"
    }

    let taken = plan-one [$generated] [] (seen-file $other) {} false
    assert ($taken.decl.preserve? | default false) "file generated, not the dotfiles' own: the original is not preserved aside"
}

def orphan-cases []: nothing -> nothing {
    let want = sha $CONTENT
    let prev = [{kind: file, target: $TARGET, hash: $want, source: null}]
    let removed = plan-module $ID [] {prev: $prev, seen: (seen-file $want), repo: $REPO} | first

    assert equal $removed.kind "remove" $"orphan unchanged: planned ($removed.kind), wants remove"
    let kept = plan-module $ID [] {prev: $prev, seen: (seen-file (sha $CONTENT_OTHER)), repo: $REPO} | first
    assert equal $kept.kind "drift" $"orphan changed: planned ($kept.kind), wants drift"
    let claimed = plan-module $ID [] {prev: $prev, seen: (seen-file $want), repo: $REPO, targets: [$TARGET]} | first
    assert equal $claimed.kind "forget" $"orphan claimed: planned ($claimed.kind), wants forget"
    # its removal put the original back from the aside, then the --then failed: only the --then is owed
    let restored = {target: $TARGET, then: [true], then_failed: true, aside: $"($TARGET).aside"}
    for o in [($restored | merge {kind: file, hash: $want, source: null}) ($restored | merge {kind: link, hash: null, source: $REPO})] {
        let owed = plan-module $ID [] {prev: [$o], seen: (seen-file (sha $CONTENT_OTHER)), repo: $REPO} | first
        assert equal $owed.kind "remove" $"orphan ($o.kind) restored, --then failed: planned ($owed.kind), wants remove"
    }
    let merged = [{kind: json, target: $TARGET, hash: null, keys: [{path: [a], set: 1, before: {absent: true}}]}]
    let unmerged = plan-module $ID [] {prev: $merged, seen: (seen-file $want), repo: $REPO} | first

    assert equal $unmerged.kind "unmerge" $"orphan merge: planned ($unmerged.kind), wants unmerge"
    let gone = plan-module $ID [] {prev: $merged, seen: (seen-none), repo: $REPO} | first
    assert equal $gone.kind "forget" $"orphan merge, file gone: planned ($gone.kind), wants forget"
    # another module merging into the same file claims only its own keys: this one's still go back
    let keys = [{path: [a], set: 1, before: {absent: true}} {path: [b], set: 2, before: {absent: true}}]
    let shared = [{kind: json, target: $TARGET, hash: null, keys: $keys}]
    let other = [{id: other/module, target: $TARGET, path: [b]}]
    let partial = plan-module $ID [] {prev: $shared, seen: (seen-file $want), repo: $REPO, targets: [$TARGET], keys: $other} | first

    assert equal [$partial.kind $partial.decl.keys.path] [unmerge [[a]]] (
        $"orphan merge, file shared: planned ($partial.kind) ($partial.decl.keys.path | to nuon), wants unmerge of [a]"
    )
    let taken = plan-module $ID [] {
        prev: $merged, seen: (seen-file $want), repo: $REPO, targets: [$TARGET], keys: [{id: other/module, target: $TARGET, path: [a]}]
    } | first
    assert equal $taken.kind "forget" $"orphan merge, key taken: planned ($taken.kind), wants forget"
    let decl = {kind: json, target: $TARGET, edits: [{path: [b], value: 2}]}
    let claims = json-claims other/module [$decl ($merged.0 | update target other.json) {kind: file, target: $TARGET}]

    assert equal $claims [{id: other/module, target: $TARGET, path: [b]} {id: other/module, target: other.json, path: [a]}] (
        $"json-claims: ($claims | to nuon)"
    )
    let own = plan-module $ID [] {
        prev: $merged, seen: (seen-file $want), repo: $REPO, targets: [$TARGET], keys: [{id: $ID, target: $TARGET, path: [a]}]
    } | first
    assert equal $own.kind "unmerge" $"orphan merge, its own claim: planned ($own.kind), wants unmerge"
    # a unit gone with its package has nothing to disable or unmask: systemctl fails on it every run
    let unit = {kind: unit, target: dot-test.service, hash: null, state: enabled}

    for c in [
        [enabled enabled disable] [enabled not-found forget] [enabled disabled forget] [enabled unreadable unreadable]
        [masked masked unmask] [masked not-found forget] [masked unreadable unreadable]
    ] {
        let a = plan-module $ID [] {prev: [($unit | update state $c.0)], seen: {paths: {}, units: {dot-test.service: $c.1}}, repo: $REPO} | first
        assert equal $a.kind $c.2 $"orphan unit ($c.0), ($c.1) now: planned ($a.kind), wants ($c.2)"
    }
}

def fold-cases [work: path]: nothing -> nothing {
    let file = $work | path join fold.json
    let seen = {paths: {$file: {target: $file, type: "", hash: null, link: null, mode: null}}, units: {}}
    let a = json-merge $file [(json-set [a] 1)] --then ["true"]
    let b = json-merge $file [(json-set [b] 2)] --then ["true"]
    let c = json-merge $file [(json-set [c] 3)] --then ["false"]
    let folded = plan-module $ID [$a $b] {seen: $seen, repo: $REPO}

    assert equal ($folded | length) 1 $"two merges with one --then: ($folded | length) actions, wants 1"
    assert equal $folded.0.decl.then ["true"] $"two merges with one --then: then ($folded.0.decl.then | to nuon), wants [true]"
    assert equal ($folded.0.decl.edits | length) 2 "two merges: the edits were not folded"
    let refused = try { plan-module $ID [$a $c] {seen: $seen, repo: $REPO} | ignore; false } catch { true }
    assert $refused "two merges with different --then were folded into one command"
}

def then-failed-cases [work: path]: nothing -> nothing {
    let file = $work | path join hooked.json
    {a: 1} | to json | save --force $file
    let seen = {paths: {$file: {target: $file, type: file, hash: (open --raw $file | sha $in), link: null, mode: "644"}}, units: {}}
    let decl = json-merge $file [(json-set [a] 1)] --then ["true"]
    let clean = plan-module $ID [$decl] {seen: $seen, repo: $REPO} | first

    assert equal $clean.kind "skip" $"merge already applied: planned ($clean.kind), wants skip"
    let prev = [{kind: json, target: $file, hash: null, at: null, then_failed: true}]
    let retried = plan-module $ID [$decl] {prev: $prev, seen: $seen, repo: $REPO} | first

    assert equal $retried.kind "merge" $"merge whose --then failed: planned ($retried.kind), wants merge"
}

def state-write-cases [work: path]: nothing -> nothing {
    let file = $work | path join state.json
    let merge = json-merge $file [(json-set [a] 1)] --then ["false"]
    let action = {module: $ID, kind: merge, target: $file, reason: "keys differ", decl: $merge, before: null, after: null}
    let keys = [{path: [a], before: {absent: true}, set: {value: 1}}]
    let failed = $action | merge {ok: false, error: "exited 1", aside: null, output: "", hash: null, at: null, keys: $keys, ms: 0}

    state-write $ID link "input" [$action] [$failed] []
    let after_fail = state-read $ID link
    assert equal $after_fail.input "" "a failed merge kept the input hash"
    assert ($after_fail.outputs | get --optional 0.then_failed | default false) "a merge whose --then failed is not marked then_failed"
    assert equal ($after_fail.outputs | get --optional 0.keys) $keys "a merge whose --then failed lost the keys it set"
    let ok = $failed | merge {ok: true, error: null}
    state-write $ID link "input" [$action] [$ok] $after_fail.outputs
    let after_ok = state-read $ID link
    assert not ($after_ok.outputs | get --optional 0.then_failed | default false) "a merge whose --then ran keeps then_failed"

    let decl = file-text $TARGET $CONTENT --mode "600"
    let write = {module: $ID, kind: create, target: $TARGET, reason: missing, decl: $decl, before: null, after: (sha $CONTENT)}
    let done = $write | merge {ok: true, error: null, aside: null, output: "", hash: (sha $CONTENT), at: 1, ms: 0}

    state-write $ID link "input" [$write] [$done] []
    let mode = state-read $ID link | get outputs | where target == $TARGET | get --optional 0.mode
    assert equal $mode "600" $"a written file records mode ($mode | to nuon), wants \"600\""

    # unlocked it ran with an undo; locked it is declared --done only, and must not lose that undo
    let ran = exec login ["true"] --key k1 --undo [logout]
    let ran_action = {module: $ID, kind: exec, target: login, reason: "", decl: $ran, before: null, after: null}
    let outcome = {ok: true, error: null, aside: null, output: "", hash: null, at: null, ms: 0}
    state-write $ID login "input" [$ran_action] [($ran_action | merge $outcome)] []
    let locked = exec login [login] --done
    let locked_action = {module: $ID, kind: skip, target: login, reason: "", decl: $locked, before: null, after: null}
    let prev = state-read $ID login | get outputs
    state-write $ID login "input" [$locked_action] [($locked_action | merge $outcome)] $prev
    let kept = state-read $ID login | get outputs | where target == login | first
    assert equal [$kept.key $kept.undo] [k1 [logout]] $"a --done skip recorded key and undo ([$kept.key $kept.undo] | to nuon), wants [k1 [logout]]"

    # a gone module's last run owns nothing: its record and the dirs it alone used go
    let gone = $"($ID)-gone/nested"
    state-write $gone link "input" [$write] [$done] []
    state-write $gone link "" [] [] []
    let gone_dir = state-path $gone link | path dirname | path dirname
    assert not ($gone_dir | path exists) $"a record owning nothing left ($gone_dir) behind"
}

# Recorded execs and steps: skipped once their evidence holds, recorded, undone when no longer declared.
def action-cases [work: path]: nothing -> nothing {
    let made = $work | path join made
    touch $made
    let absent = $work | path join absent
    let ran = {|d| [{kind: $d.kind, target: $d.target, key: "v1", source: $d.creates, undo: $d.undo}] }

    let cases = [
        [name decl prev kind];
        ["plain exec runs every time" (exec e [echo]) [] exec]
        ["creates present" (exec e [echo] --creates $made) [] skip]
        ["creates absent" (exec e [echo] --creates $absent) [] exec]
        ["key never run" (exec e [echo] --key v1) [] exec]
        ["key unchanged" (exec e [echo] --key v1) (do $ran (exec e [echo] --key v1)) skip]
        ["key changed" (exec e [echo] --key v2) (do $ran (exec e [echo] --key v2)) exec]
        ["key unchanged, creates gone" (exec e [echo] --key v1 --creates $absent) (do $ran (exec e [echo] --creates $absent)) exec]
        ["done" (exec e [echo] --done) [] skip]
        ["undo alone runs every time" (exec e [echo] --undo [echo]) [] exec]
        ["step key unchanged" (step s --key v1) (do $ran (step s --key v1)) skip]
        ["step creates present" (step s --creates $made) [] skip]
        ["plain step runs every time" (step s) [] step]
    ]

    for c in $cases {
        let a = plan-module $ID [$c.decl] {prev: $c.prev, seen: {paths: {}, units: {}}, repo: $REPO} | first
        assert equal $a.kind $c.kind $"action ($c.name): planned ($a.kind), wants ($c.kind)"
    }

    let undo_marker = $work | path join undone
    let recorded = [{kind: exec, target: e, key: v1, source: null, undo: [touch $undo_marker]}]
    let orphan = plan-module $ID [] {prev: $recorded, seen: {paths: {}, units: {}}, repo: $REPO} | first

    assert equal $orphan.kind "undo" $"orphan exec with --undo: planned ($orphan.kind), wants undo"
    let forgotten = plan-module $ID [] {prev: [($recorded.0 | update undo [])], seen: {paths: {}, units: {}}, repo: $REPO} | first
    assert equal $forgotten.kind "forget" $"orphan exec without --undo: planned ($forgotten.kind), wants forget"

    let undone = apply-module [$orphan] ($work | path join gone-module) user | first
    assert $undone.ok $"undo failed: ($undone.error)"
    assert ($undo_marker | path exists) "undo did not run its argv"
    state-write $ID system "input" [$orphan] [$undone] $recorded
    assert ((state-read $ID system).outputs | is-empty) "a ran undo kept its record"
    let failed = $undone | merge {ok: false, error: "exited 1"}
    state-write $ID system "input" [$orphan] [$failed] $recorded
    assert equal (state-read $ID system).outputs $recorded "a failed undo dropped its record, so it would never retry"
    let toolless = $orphan | update decl.undo [dot-test-no-such-tool uninstall]
    let skipped = apply-module [$toolless] ($work | path join gone-module) user | first

    assert $skipped.ok $"an undo whose tool is gone failed: ($skipped.error)"

    let decl = exec e [echo] --key v3 --undo [rm x]
    let planned = plan-module $ID [$decl] {seen: {paths: {}, units: {}}, repo: $REPO} | first
    let ok = $planned | merge {ok: true, pending: null, error: null, aside: null, output: "", hash: null, at: null, ms: 0}

    state-write $ID system "input" [$planned] [$ok] []
    let out = (state-read $ID system).outputs | first
    assert equal [$out.key $out.undo] [v3 [rm x]] $"a ran exec records ($out | to nuon), wants key v3 and its undo"
    let waiting_dir = $work | path join pending-module
    mkdir $waiting_dir
    "export def wait [] { print \"the forge is not reachable\"; exit 3 }\n" | save --force ($waiting_dir | path join mod.nu)
    let waiting = plan-module $ID [(step wait --key k1)] {seen: {paths: {}, units: {}}, repo: $REPO}
    let outcome = apply-module $waiting $waiting_dir user | first

    assert ($outcome.ok and $outcome.pending == "the forge is not reachable") (
        $"a step exiting 3 is ($outcome | select ok pending error | to nuon), wants pending with its last line"
    )
    state-write $ID system "input" $waiting [$outcome] []
    assert ((state-read $ID system).outputs | is-empty) "a pending step was recorded as done"
    let unrecorded = plan-module $ID [(exec p [echo])] {seen: {paths: {}, units: {}}, repo: $REPO} | first
    let ran = $unrecorded | merge {ok: true, pending: null, error: null, aside: null, output: "", hash: null, at: null, ms: 0}
    state-write $ID system "input" [$unrecorded] [$ran] []
    assert ((state-read $ID system).outputs | is-empty) "a plain exec left a record"
}

# Three files and an exec sharing one --then run it once; a failed --then fails each of them.
def then-once-cases [work: path]: nothing -> nothing {
    let count = $work | path join then-count
    let then = [sh -c $"echo x >> ($count)"]
    let files = [a b c] | each {|n| file-text ($work | path join $"then-($n)") $n --then $then }
    let decls = $files ++ [(exec e ["true"] --then $then)]
    let paths = $files | reduce --fold {} {|f, acc|
        $acc | insert $f.target {target: $f.target, type: "", hash: null, link: null, mode: null}
    }

    let seen = {paths: $paths, units: {}}
    let actions = plan-module $ID $decls {seen: $seen, repo: $REPO}
    let outcomes = apply-module $actions $work user

    assert ($outcomes | all { $in.ok }) $"a shared --then failed: ($outcomes | where not ok | get error | to nuon)"
    assert equal (open --raw $count | lines | length) 1 $"a --then shared by four actions ran (open --raw $count | lines | length) times, wants 1"
    let broken = $files | each { update then ["false"] | update content "changed" }
    let again = plan-module $ID $broken {seen: (observe $broken.target [] user), repo: $REPO, force: true}
    let failed = apply-module $again $work user

    assert ($failed | all { not $in.ok }) "a failed shared --then left some of its actions ok, so they would not retry"
}

# A file no longer declared runs the --then it was written with, so the daemon drops it without a reboot.
def then-on-remove-cases [work: path]: nothing -> nothing {
    let count = $work | path join remove-then-count
    let decl = file-text ($work | path join removed-conf) "x" --then [sh -c $"echo x >> ($count)"]
    let written = plan-module $ID [$decl] {seen: (observe [$decl.target] [] user), repo: $REPO}
    let outcomes = apply-module $written $work user

    state-write $ID remove-then "input" $written $outcomes []
    rm --force $count
    let prev = state-read $ID remove-then | get outputs
    let removal = plan-module $ID [] {prev: $prev, seen: (observe [$decl.target] [] user), repo: $REPO}
    assert equal ($removal | get kind) [remove] $"an undeclared file planned ($removal | get kind | to nuon), wants [remove]"

    let removed = apply-module $removal $work user
    assert ($removed | all { $in.ok }) $"removing a hooked file failed: ($removed | where not ok | get error | to nuon)"
    assert not ($decl.target | path exists) "an undeclared file was not removed"
    assert ($count | path exists) "removing a file did not run its --then"

    # a --then that reads the file itself (systemd-sysusers <file>) would fail once it is gone
    let reader = file-text ($work | path join read-conf) "x" --then [cat ($work | path join read-conf)]
    let read_written = plan-module $ID [$reader] {seen: (observe [$reader.target] [] user), repo: $REPO}
    state-write $ID remove-reader "input" $read_written (apply-module $read_written $work user) []
    let read_prev = state-read $ID remove-reader | get outputs
    let read_removed = apply-module (plan-module $ID [] {prev: $read_prev, seen: (observe [$reader.target] [] user), repo: $REPO}) $work user
    assert ($read_removed | all { $in.ok }) $"a --then naming its removed file ran: ($read_removed | where not ok | get error | to nuon)"

    # a then-step loads its module's dir: once the module is deleted from the repo it can never run again
    let gone_dir = $work | path join deleted-module
    let own = file-text ($work | path join gone-conf) "x" --then [(nu-bin) --no-config-file -c $"use ($gone_dir | to nuon) [reload]; reload"]
    mkdir $gone_dir
    "export def reload [] {}\n" | save --force ($gone_dir | path join mod.nu)
    let own_written = plan-module $ID [$own] {seen: (observe [$own.target] [] user), repo: $REPO}
    state-write $ID remove-gone "input" $own_written (apply-module $own_written $gone_dir user) []
    rm --recursive $gone_dir
    let own_prev = state-read $ID remove-gone | get outputs
    let own_removal = plan-module $ID [] {prev: $own_prev, seen: (observe [$own.target] [] user), repo: $REPO}
    let own_removed = apply-module $own_removal $gone_dir user
    assert ($own_removed | all { $in.ok }) $"a deleted module's then-step failed its removal: ($own_removed | where not ok | get error | to nuon)"
    state-write $ID remove-gone "input" $own_removal $own_removed $own_prev
    assert ((state-read $ID remove-gone).outputs | is-empty) "a deleted module's removal kept its record, so every apply would retry it"
}

# A file dot took over goes back to its original on removal, also when the --then of its first write failed.
def takeover-then-cases [work: path]: nothing -> nothing {
    let file = $work | path join taken-conf
    "original\n" | save $file

    let round = {|decls|
        let prev = state-read $ID takeover | get outputs
        let actions = plan-module $ID $decls {prev: $prev, seen: (observe [$file] [] user), recorded: (recorded-hashes), repo: $REPO}
        let outcomes = apply-module $actions $work user
        state-write $ID takeover "input" $actions $outcomes $prev
        {kinds: ($actions | get kind), ok: ($outcomes | all { $in.ok })}
    }

    let ran = $work | path join takeover-ran
    assert equal (do $round [(file-text $file "dot\n" --then ["false"])]) {kinds: [update], ok: false} "takeover with a failing --then"
    assert equal (do $round [(file-text $file "dot\n" --then [touch $ran])]) {kinds: [record], ok: true} "the apply after a failed --then"
    assert ($ran | path exists) "the apply after a failed --then did not run it again"
    assert equal (do $round [(file-text $file "dot\n" --then [touch $ran])]) {kinds: [skip], ok: true} "a --then that went through is not owed"
    do $round [] | ignore
    assert equal (open --raw $file) "original\n" "a removal after a failed --then lost the original"
}

# A retired key goes back to what it held before dot set it, but a hand edit stays and a pre-tracking record is kept.
def merge-keys-cases [work: path]: nothing -> nothing {
    let file = $work | path join keys.json
    {a: 1, c: 5} | to json | save --force $file

    let run = {|decls, prev|
        let seen = observe [$file] [] user
        let actions = plan-module $ID $decls {prev: $prev, seen: $seen, repo: $REPO}
        let outcomes = apply-module $actions $work user

        state-write $ID link "input" $actions $outcomes $prev
        (state-read $ID link).outputs
    }

    let first = do $run [(json-merge $file [(json-set [b] 2) (json-set [c] 6)])] []
    assert equal (open $file) {a: 1, c: 6, b: 2} "the merge did not land"
    let keys = $first | first | get keys
    assert equal ($keys | where path == [c] | first | get before) {value: 5} $"c's before is ($keys | to nuon), wants 5"
    let second = do $run [(json-merge $file [(json-set [b] 2)])] $first
    assert equal (open $file) {a: 1, c: 5, b: 2} $"a key no longer declared did not go back: (open $file | to nuon)"
    # a key moved to another module that merged it first stays: its record holds it, so it would not merge again
    let moved = plan-module $ID [(json-merge $file [(json-set [d] 3)])] {
        prev: $second, seen: (observe [$file] [] user), repo: $REPO, keys: [{id: other/module, target: $file, path: [b]}]
    } | first
    assert equal $moved.decl.drop [] $"a key another module sets now is dropped: ($moved.decl.drop | to nuon)"
    {a: 1, c: 5, b: 7} | to json | save --force $file
    let third = do $run [] $second
    assert equal (open $file) {a: 1, c: 5, b: 7} $"a hand edit was undone: (open $file | to nuon)"
    assert ($third | is-empty) "a retired merge kept its record"
    {a: 1, b: 2} | to json | save --force $file
    do $run [] [{kind: json, target: $file, hash: null, at: null, keys: [{path: [b], before: {absent: true}, set: {value: 2}}]}] | ignore
    assert equal (open $file) {a: 1} $"a retired merge left its key: (open $file | to nuon)"
    {a: 1, b: 2} | to json | save --force $file
    let legacy = plan-module $ID [] {prev: [{kind: json, target: $file, hash: null, at: null}], seen: (observe [$file] [] user), repo: $REPO} | first
    assert equal $legacy.kind "forget" $"a record from before keys were tracked planned ($legacy.kind), wants forget"
}

def ledger-diff-cases []: nothing -> nothing {
    let cases = [
        [name owned declared installed keep dropped by_hand];
        ["declared and installed" [a] [a] [a] [] [] []]
        ["dropped, still installed" [a b] [a] [a b] [] [b] []]
        ["dropped, already gone" [a b] [a] [a] [] [] []]
        ["installed by hand" [a] [a] [a c] [] [] [c]]
        ["declared, not yet installed" [] [a] [] [] [] []]
        ["nothing recorded" [] [] [c] [] [] [c]]
        ["kept by hand" [a] [a] [a c d] [c] [] [d]]
        ["kept, dropped" [a b] [a] [a b] [b] [] []]
        ["kept, declared" [a] [a] [a] [a] [] []]
        ["kept, not installed" [] [] [c] [x] [] [c]]
    ]

    for c in $cases {
        let got = ledger-diff $c.owned $c.declared $c.installed $c.keep
        assert equal $got {dropped: $c.dropped, by_hand: $c.by_hand} $"ledger-diff ($c.name): got ($got | to nuon)"
    }

    assert equal (ledger-diff [a b] [a] [a b c]) {dropped: [b], by_hand: [c]} "ledger-diff without keep spares nothing"
}

# Recorded [a b], declared [a d], installed [a b c]: b is dropped, c installed by hand.
def ledger-remove-cases []: nothing -> nothing {
    let record = {|n| $n | to nuon | save ($env.DOT_TEST_REMOVED) }

    let cases = [
        [name keep yes offer remove ledger removed];
        ["yes removes the dropped, the by hand still ask" [] true true $record [a] [b]]
        ["without the offer the by hand are only listed" [] true false $record [a] [b]]
        ["keep spares the by hand" [c] true true $record [a] [b]]
        ["keep spares the dropped, forgotten" [b] true true $record [a] []]
        ["keep spares both, nothing called" [b c] true true $record [a] []]
        ["no terminal keeps them recorded" [] false true $record [a b] []]
        ["a failed removal keeps them recorded" [] true true {|n| error make {msg: "uninstall failed"} } [a b] []]
    ]

    for c in $cases {
        rm --force $env.DOT_TEST_REMOVED
        ledger-set test [a b]
        ledger-remove test [a d] [a b c] $c.keep $c.yes $c.remove --offer-by-hand=$c.offer
        let got = ledger-get test
        assert equal $got $c.ledger $"ledger-remove ($c.name): ledger ($got | to nuon), wants ($c.ledger | to nuon)"
        let removed = if ($env.DOT_TEST_REMOVED | path exists) { open --raw $env.DOT_TEST_REMOVED | from nuon } else { [] }
        assert equal $removed $c.removed $"ledger-remove ($c.name): removed ($removed | to nuon), wants ($c.removed | to nuon)"
    }

    ledger-set test [b]
    ledger-remove test [a d] [a b c] [] true {|n| error make {msg: "an incomplete run removes nothing"} } --incomplete
    assert equal (ledger-get test) [a b] "ledger-remove --incomplete records the installed declared, removes nothing"
}

# One call for all paths, its NUL-ended answers in order; a short or failed batch asks each path instead.
def ask-batch-cases []: nothing -> nothing {
    let paths = [/p/one /p/two]
    let each_path = {|p| $"each ($p)" }

    let cases = [
        [name batch wants];
        ["whole batch" {|ps| ^printf 'a\0b\0' } {/p/one: a, /p/two: b}]
        ["short batch" {|ps| ^printf 'a\0' } {/p/one: "each /p/one", /p/two: "each /p/two"}]
        ["failed batch" {|ps| ^sh -c "printf 'a\\0b\\0'; exit 1" } {/p/one: "each /p/one", /p/two: "each /p/two"}]
    ]

    for c in $cases {
        let got = ask-batch $paths $c.batch $each_path
        assert equal $got $c.wants $"ask-batch ($c.name): got ($got | to nuon), wants ($c.wants | to nuon)"
    }

    assert equal (ask-batch [] {|ps| ^false } $each_path) {} "ask-batch: no paths answers something"
}

# Under an unsearchable directory a target is unreadable, not missing; under an absent one it is a create.
def hidden-cases [work: path]: nothing -> nothing {
    let closed = $work | path join closed
    mkdir ($closed | path join sub)
    let hidden = $closed | path join sub file
    let absent = $work | path join absent sub file

    ^chmod 000 $closed
    let seen = observe [$hidden $absent] [] user
    ^chmod 700 $closed
    assert equal ($seen.paths | values | select type hash) [[type hash]; [unreadable unreadable] ["" null]] $"observe hidden: ($seen.paths | to nuon)"
    let planned = plan-module $ID [(file-text $hidden $CONTENT) (file-text $absent $CONTENT)] {seen: $seen, repo: $REPO} | get kind
    assert equal $planned [unreadable create] $"plan of a hidden and an absent target: ($planned | to nuon)"
    let orphan = plan-module $ID [] {prev: [{kind: file, target: $hidden, hash: (sha $CONTENT), source: null}], seen: $seen, repo: $REPO} | first
    assert equal $orphan.kind unreadable $"orphan under a closed directory: ($orphan.kind) ($orphan.reason)"
}

# A write that fails midway leaves neither a target nor its temp.
def write-failed-cases [work: path]: nothing -> nothing {
    let dir = $work | path join write-failed
    let target = $dir | path join file
    let actions = plan-module $ID [(file-text $target $CONTENT --mode "no-mode")] {seen: (observe [$target] [] user), repo: $REPO}
    let outcome = apply-module $actions $work user | first

    assert not $outcome.ok "a file with an invalid mode was written"
    assert str contains $outcome.error "chmod" $"a failed write names no cause: ($outcome.error)"
    assert equal (glob ($dir | path join "*")) [] "a failed write left a file behind"
}

# systemctl without a manager to ask prints no state: the unit is unreadable, never taken as gone.
def unit-unanswered-cases [work: path]: nothing -> nothing {
    let bin = $work | path join no-bus-bin
    mkdir $bin
    "#!/bin/sh\necho 'Failed to connect to user scope bus' >&2\nexit 1\n" | save ($bin | path join systemctl)
    ^chmod +x ($bin | path join systemctl)
    let seen = with-env {PATH: ($env.PATH | prepend $bin)} { observe [] [a.service b.service] user }
    assert equal $seen.units {a.service: unreadable, b.service: unreadable} $"units without a bus: ($seen.units | to nuon)"
}

# Declarations root alone can read plan unreadable and keep the record, never a removal; as root it is an error.
def root-decides-cases []: nothing -> nothing {
    let prev = [{kind: file, target: $TARGET, hash: (sha $CONTENT), source: null}]
    let planned = plan-module $ID [(root-decides $REPO) (file-text $TARGET $CONTENT_OTHER)] {
        prev: $prev, seen: (seen-file (sha $CONTENT)), repo: $REPO
    }

    assert equal ($planned | select kind target) [[kind target]; [unreadable $REPO]] $"root-decides: ($planned | select kind target | to nuon)"

    if (is-admin) {
        assert ((try { plan-module $ID [(root-decides $REPO)] {seen: (seen-none), repo: $REPO}; "" } catch {|e| $e.msg }) | str contains "as root") (
            "root-decides as root planned"
        )
    }
}

# Enabling a masked unit unmasks it first: systemctl enable refuses a masked one.
def unmask-cases [work: path]: nothing -> nothing {
    let bin = $work | path join unmask-bin
    let calls = $work | path join systemctl-calls

    mkdir $bin
    $"#!/bin/sh\necho \"$*\" >> ($calls)\n" | save --force ($bin | path join systemctl)
    ^chmod +x ($bin | path join systemctl)
    let seen = {paths: {}, units: {"dot-test.service": masked}}
    let planned = plan-module $ID [(unit-enable dot-test.service)] {seen: $seen, repo: $REPO} | first

    assert equal $planned.kind "enable" $"enable a masked unit: planned ($planned.kind), wants enable"
    let done = with-env {PATH: ([$bin] ++ $env.PATH)} { apply-module [$planned] ($work | path join unmask-module) user | first }
    assert $done.ok $"enable a masked unit failed: ($done.error)"
    let got = open --raw $calls | lines
    assert equal $got ["--user unmask dot-test.service" "--user enable dot-test.service"] $"enable a masked unit ran ($got | to nuon)"
}

# Plans decls over the record named verb, applies them and records the outcome: each action's kind, and whether all went.
def record-round [work: path, verb: string, decls: list<record>, units: record = {}]: nothing -> record {
    let prev = state-read $ID $verb | get outputs
    let files = $decls ++ $prev | where kind != unit | get target | uniq
    let seen = observe $files [] user | merge {units: $units}
    let actions = plan-module $ID $decls {prev: $prev, seen: $seen, recorded: (recorded-hashes), repo: $REPO}
    let outcomes = apply-module $actions $work user
    state-write $ID $verb "input" $actions $outcomes $prev
    {kinds: ($actions | get kind), ok: ($outcomes | all { $in.ok })}
}

# A changed file whose --then failed: the next apply owes the --then, also when the wanted content moved on meanwhile.
def landed-cases [work: path]: nothing -> nothing {
    let file = $work | path join landed
    let ran = $work | path join landed-ran
    let round = {|text, then| record-round $work landed [(file-text $file $text --then $then)] }

    assert equal (do $round "v1\n" ["true"]) {kinds: [create], ok: true} "landed: the first write"
    assert equal (do $round "v2\n" ["false"]) {kinds: [update], ok: false} "landed: the update whose --then fails"
    assert equal (do $round "v2\n" [touch $ran]) {kinds: [record], ok: true} "landed: the owed --then was forgotten"
    assert ($ran | path exists) "landed: the owed --then did not run"
    assert equal (do $round "v3\n" ["false"]) {kinds: [update], ok: false} "landed: another update whose --then fails"
    assert equal (do $round "v4\n" ["true"]) {kinds: [update], ok: true} "landed: dot's own write read as a hand edit"
}

# systemctl enable --now enables, then starts: a start that failed is tried again, a unit stopped by hand is not started.
def start-failed-cases [work: path]: nothing -> nothing {
    let bin = $work | path join start-bin
    let start_exit = $work | path join start-exit
    mkdir $bin
    $"#!/bin/sh\nexit $\(cat ($start_exit)\)\n" | save ($bin | path join systemctl)
    ^chmod +x ($bin | path join systemctl)
    let round = {|state| record-round $work start [(unit-enable dot-test.service --now)] {"dot-test.service": $state} }

    with-env {PATH: ([$bin] ++ $env.PATH)} {
        "1" | save --force $start_exit
        assert equal (do $round disabled) {kinds: [enable], ok: false} "start: the first enable --now"
        "0" | save --force $start_exit
        assert equal (do $round enabled) {kinds: [enable], ok: true} "start: a failed start was not tried again"
        assert equal (do $round enabled) {kinds: [skip], ok: true} "start: a unit stopped by hand was started"
    }
}

# A run killed after apply-module and before state-write leaves only state-write-ahead's record.
def killed-cases [work: path]: nothing -> nothing {
    let file = $work | path join killed-conf
    let settings = $work | path join killed.json
    let ran = $work | path join killed-ran
    {theme: mine} | to json | save $settings

    let round = {|decls, killed|
        let prev = state-read $ID killed | get outputs
        let actions = plan-module $ID $decls {prev: $prev, seen: (observe [$file $settings] [] user), recorded: (recorded-hashes), repo: $REPO}
        state-write-ahead $ID killed $actions $prev
        # its --then never ran
        let actions = if $killed { $actions | update decl { upsert then [] } } else { $actions }
        let outcomes = apply-module $actions $work user
        if not $killed { state-write $ID killed "input" $actions $outcomes $prev }
        $actions | get kind
    }

    do $round [(file-text $file "v1\n")] false | ignore
    let decls = [(file-text $file "v2\n" --then [touch $ran]) (json-merge $settings [(json-set [theme] dots)])]
    assert equal (do $round $decls true) [update merge] "killed: the run that dies"
    assert equal [(open --raw $file) (open $settings).theme] ["v2\n" dots] "killed: it died before its writes, so it tests nothing"
    assert equal (state-read $ID killed).input "" "killed: the record reads as converged"
    do $round $decls false | ignore
    assert ($ran | path exists) "killed: the --then it never ran was forgotten"
    do $round [(file-text $file "v2\n")] false | ignore
    assert equal (open $settings).theme mine "killed: the value before dot's was lost"
}

# A file changed between the plan and its write is kept aside; one that still holds what the plan saw is not.
def edited-cases [work: path]: nothing -> nothing {
    let file = $work | path join edited
    let planned = {|text| plan-module $ID [(file-text $file $text)] {
        prev: [{kind: file, target: $file, hash: (sha "one\n"), mode: "644"}], seen: (observe [$file] [] user), repo: $REPO
    } }

    "one\n" | save $file
    let plain = apply-module (do $planned "two\n") $work user | first
    assert equal $plain.aside null "edited: an untouched file was kept aside"
    "one\n" | save --force $file
    let actions = do $planned "two\n"
    "mine\n" | save --force $file
    let edited = apply-module $actions $work user | first
    assert equal (open --raw $file) "two\n" "edited: the planned write did not land"
    assert ($edited.aside != null and (open --raw $edited.aside) == "mine\n") $"edited: the edit made under the run is lost: ($edited.aside)"
}

# A row of unit writes reloads systemd once, before the next other action and once more before the --then hooks; a
# failed reload fails the writes it covered.
def reload-batch-cases [work: path]: nothing -> nothing {
    let bin = $work | path join reload-bin
    let calls = $work | path join reload-calls
    let units = $work | path join reload-config systemd user
    let reload_exit = $work | path join reload-exit
    let dir = $work | path join reload-module

    mkdir $bin $dir
    $"#!/bin/sh\necho \"$*\" >> ($calls)\nexit $\(cat ($reload_exit) 2>/dev/null || echo 0\)\n" | save --force ($bin | path join systemctl)
    ^chmod +x ($bin | path join systemctl)

    with-env {PATH: ([$bin] ++ $env.PATH), XDG_CONFIG_HOME: ($work | path join reload-config)} {
        let decls = [
            (file-text ($units | path join a.service) $CONTENT)
            (file-text ($units | path join b.service.d x.conf) $CONTENT)
            (exec e [sh -c $"echo exec >> ($calls)"])
            (file-text ($units | path join c.service) $CONTENT --then [sh -c $"echo then >> ($calls)"])
        ]
        let paths = $decls | where kind == file | each {|d|
            {$d.target: {target: $d.target, type: "", hash: null, link: null, mode: null}}
        } | into record

        let seen = {paths: $paths, units: {}}
        let apply = {|| apply-module (plan-module $ID $decls {seen: $seen, repo: $REPO}) $dir user }

        let done = do $apply
        assert ($done | all { $in.ok }) $"reload batch failed: ($done | where not ok | select target error | to nuon)"
        let got = open --raw $calls | lines
        assert equal $got ["--user daemon-reload" exec "--user daemon-reload" then] $"reload batch ran ($got | to nuon)"

        rm --force $calls
        "1" | save --force $reload_exit
        let failed = do $apply | where not ok | get target
        let want = [a.service b.service.d/x.conf c.service] | each {|name| $units | path join $name }
        assert equal $failed $want $"failed reload fails its writes: ($failed | to nuon)"

        # a removed drop-in reloads before its --then restarts the unit, a removed unit file only after its own
        rm --force $calls $reload_exit
        let hooked = [
            (file-text ($units | path join d.service.d y.conf) $CONTENT --then [sh -c $"echo dropin >> ($calls)"])
            (file-text ($units | path join d.service) $CONTENT --then [sh -c $"echo unit >> ($calls)"])
        ]
        let written = plan-module $ID $hooked {seen: (observe $hooked.target [] user), repo: $REPO}
        state-write $ID reload-remove "input" $written (apply-module $written $dir user) []
        rm --force $calls
        let removal = plan-module $ID [] {prev: (state-read $ID reload-remove | get outputs), seen: (observe $hooked.target [] user), repo: $REPO}
        let removed = apply-module $removal $dir user
        assert ($removed | all { $in.ok }) $"removing unit files failed: ($removed | where not ok | select target error | to nuon)"
        let got = open --raw $calls | lines
        let reload = "--user daemon-reload"
        assert equal ($got | first) $reload $"a removed drop-in's --then ran before its reload: ($got | to nuon)"
        assert equal ($got | last) $reload $"a removed unit file was not reloaded after its --then: ($got | to nuon)"
        assert equal ($got | skip 1 | drop 1 | sort) [dropin unit] $"removing a drop-in and a unit file ran ($got | to nuon)"
    }
}

def main [] {
    ask-batch-cases
    let work = mktemp --directory

    try {
        with-env {XDG_STATE_HOME: ($work | path join state), DOT_LAYER: user, DOT_RUN_ID: "", DOT_RUN_FILE: "", FAILURES_FILE: ""} {
            file-cases
            orphan-cases
            fold-cases $work
            then-failed-cases $work
            state-write-cases $work
            action-cases $work
            then-once-cases $work
            then-on-remove-cases $work
            takeover-then-cases $work
            merge-keys-cases $work
            hidden-cases $work
            write-failed-cases $work
            unit-unanswered-cases $work
            root-decides-cases
            unmask-cases $work
            reload-batch-cases $work
            landed-cases $work
            start-failed-cases $work
            killed-cases $work
            edited-cases $work

            with-env {DOTFILES_UNATTENDED: "1", DOT_TEST_REMOVED: ($work | path join removed)} {
                ledger-diff-cases
                ledger-remove-cases
            }
        }
    } catch {|e|
        rm --recursive --force $work
        error make $e
    }

    rm --recursive --force $work
}
