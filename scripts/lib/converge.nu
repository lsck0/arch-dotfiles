# Plan and apply for native modules; the per-verb records are the one record of what a module wrote.

use std/assert
use log.nu *
use state.nu [
    dir-create state-dir state-locked path-kind file-replace-in-place nu-bin save-atomic clock-now bound-env recorded-hashes flag
    LIB_DIR SYSTEM_STATE EXIT_PENDING
]
use preserve.nu [sync-guard preserve-aside preserve-copies]
use json.nu [json-edits-apply json-keys json-keys-restore]
use module.nu [DECL_KEYS DECL_KINDS unit-dir]
use ini.nu [ini-apply]
use cause.nu [cause-from-error cause-from-output cause-text argv-text]
use online.nu [network-offline remote-pending]
use proc.nu [succeeds]

export const UNREADABLE = "unreadable"
const UNFINISHED_REASON = "its --then or daemon-reload failed last time"
const UNIT_UNFINISHED_REASON = "its --now start or stop failed last time"
const UNREADABLE_REASON = "unreadable as this user, checked at apply"
# a step or exec past this is killed with its whole tree; a declaration's --timeout overrides it
export const STEP_TIMEOUT = 20min
const STEP_TIMEOUT_ENV = "DOT_STEP_TIMEOUT"
# a --then is a restart or a reload
const THEN_TIMEOUT = 5min
# a sibling module's daemon-reload is over by then
const SYSTEMCTL_RETRY_WAIT = 1sec
const SCOPES = [user system]
# plan-module makes these; apply-module leaves skip and drift alone
const ACTION_KINDS = [
    create update record skip drift unreadable merge unmerge enable disable mask unmask exec step undo remove forget
]
# the unit actions a --now adds a start or stop to
const NOW_KINDS = [enable disable mask]
const SHA256_HEX_LENGTH = 64
# a second run of each leaves the same state
const SYSTEMCTL_VERBS = [enable disable mask unmask daemon-reload]

# The record of what a module's verb owns: <state>/modules/<id>/<verb>.nuon.
export def state-path [id: string, verb: string]: nothing -> path {
    assert ($id !~ '^/|^$|\.\.') $"state-path: '($id)' is no module id"
    assert ($verb =~ '^[a-z-]+$') $"state-path ($id): '($verb)' is no verb"
    state-dir | path join modules $id $"($verb).nuon"
}

export def state-read [id: string, verb: string]: nothing -> record {
    let file = state-path $id $verb
    let empty = {input: "", run: "", time: "", outputs: []}
    if not ($file | path exists) { return $empty }
    try { open $file } catch { log-warn $"($file): unreadable record, taken as empty: its outputs are no longer tracked"; $empty }
}

# Rejects non-declarations before observing, so a bad one fails only its module.
export def decls-check [id: string, decls: list]: nothing -> nothing {
    assert ($id != "") "decls-check: declarations of no module"
    for decl in $decls {
        if ($decl | describe) !~ '^record' { error make {msg: $"($id) declares ($decl | to nuon), not one declaration"} }

        if ($decl | columns | sort) != ($DECL_KEYS | sort) {
            error make {msg: $"declaration of ($id) has keys ($decl | columns | str join ' '), wants ($DECL_KEYS | str join ' '): ($decl | to nuon)"}
        }

        if $decl.kind not-in $DECL_KINDS { error make {msg: $"($id) declares a ($decl.kind), not one of ($DECL_KINDS | str join ' ')"} }
        if ($decl.target | describe) != "string" {
            error make {msg: $"($id) declares a ($decl.kind) with target ($decl.target | to nuon), not a path"}
        }
    }
}

# Each unit's is-enabled answer, not-found included; UNREADABLE when systemctl reaches no manager (no user bus).
export def unit-states [scope: string, units: list<string>]: nothing -> list<string> {
    assert ($scope in $SCOPES) $"unit-states: systemctl has no --($scope)"
    # without a unit is-enabled only prints its usage
    assert ($units | is-not-empty) "unit-states: no unit to ask about"
    # an error leaves a unit without a line, so a short batch falls back to asking each
    let batch = ^systemctl $"--($scope)" is-enabled ...$units | complete | get stdout | lines
    if ($batch | length) == ($units | length) { return $batch }
    $units | each {|u| ^systemctl $"--($scope)" is-enabled $u | complete | get stdout | str trim | default --empty $UNREADABLE }
}

# One external call for every path, its NUL-ended answers in order; an answer short (a path gone meanwhile) asks each.
export def ask-batch [paths: list<string>, batch: closure, each_path: closure]: nothing -> record {
    if ($paths | is-empty) { return {} }
    let run = do $batch $paths | complete
    let answers = $run.stdout | split row (char nul) | drop
    let got = if $run.exit_code == 0 and ($answers | length) == ($paths | length) { $answers } else { $paths | each {|p| do $each_path $p } }

    let asked = $paths | zip $got | into record
    assert (($asked | columns | length) == ($paths | uniq | length)) $"ask-batch: ($asked | columns | length) answers for ($paths | length) paths"
    $asked
}

# Whether what is in dir cannot be looked up: its nearest existing ancestor is not searchable by this user.
export def dir-hidden [dir: path]: nothing -> bool {
    assert ($dir | str starts-with "/") $"dir-hidden: ($dir) depends on the working directory"
    mut nearest = $dir

    while (path-kind $nearest) == "" and ($nearest | path dirname) != $nearest { $nearest = $nearest | path dirname }
    assert ((path-kind $nearest) != "") $"dir-hidden: no ancestor of ($dir) exists"
    succeeds test -e $nearest -a ! -x $nearest
}

# What is on disk now for each target (UNREADABLE when it cannot be looked at) and each unit's state; known: reused.
export def observe [targets: list<string>, units: list<string>, scope: string, known: record = {paths: {}, units: {}}]: nothing -> record {
    assert ($scope in $SCOPES) $"observe: systemctl has no --($scope)"
    assert ($targets | all { $in starts-with "/" }) $"observe: a target depends on the working directory: ($targets | first 3 | str join ' ')"
    assert (($known | columns | sort) == [paths units]) $"observe: known holds ($known | columns | str join ' '), not paths and units"
    let found = $targets | uniq | where $it not-in $known.paths | par-each --keep-order {|t| {target: $t, type: (path-kind $t)} }
    # root searches every directory; a user planning the system layer does not, and what it cannot see is not missing
    let hidden = if (is-admin) { [] } else { $found | where type == "" | each { $in.target | path dirname } | uniq | where { dir-hidden $in } }
    let kinds = $found | each {|k| if $k.type == "" and ($k.target | path dirname) in $hidden { $k | update type $UNREADABLE } else { $k } }
    # one stat and one readlink for all, not one each: a plan observes a few thousand targets
    let files = $kinds | where type == file | get target
    let modes = ask-batch $files {|ps| ^stat --printf '%a\0' ...$ps } {|p| try { ^stat -c "%a" $p | str trim } catch { null } }
    let links = ask-batch ($kinds | where type == symlink | get target) {|ps| ^readlink -z ...$ps } {|p|
        try { ^readlink $p | str trim --right --char "\n" } catch { null }
    }

    let paths = $kinds | par-each --keep-order {|k|
        {
            target: $k.target
            type: $k.type
            hash: (if $k.type == file {
                try { open --raw $k.target | hash sha256 } catch { $UNREADABLE }
            } else if $k.type == $UNREADABLE { $UNREADABLE } else { null })
            link: ($links | get --optional $k.target)
            mode: ($modes | get --optional $k.target)
        }
    }

    let unit_names = $units | uniq | where $it not-in $known.units
    let states = if ($unit_names | is-empty) { [] } else { unit-states $scope $unit_names }
    # zip drops what has no partner, and a unit would read as not-found
    assert (($states | length) == ($unit_names | length)) $"observe: ($states | length) states for ($unit_names | length) units"

    let seen = {
        paths: ($known.paths | merge ($paths | each {|p| [$p.target $p] } | into record))
        units: ($known.units | merge ($unit_names | zip $states | into record))
    }
    let count = ($known.paths | columns | length) + ($found | length)
    assert (($seen.paths | columns | length) == $count) $"observe: ($seen.paths | columns | length) targets seen, asked for ($count)"
    $seen
}

# observe for declarations or recorded outputs: their files and links as paths, their units as units.
export def observe-outputs [items: list, scope: string, known: record = {paths: {}, units: {}}]: nothing -> record {
    let paths = $items | where kind not-in [unit exec step] | get --optional target | default []
    observe $paths ($items | where kind == unit | get --optional target | default []) $scope $known
}

# The previous apply's output of this kind on target, null without one.
def prev-of [prev: list<record>, kind: string, target: string]: nothing -> any {
    assert ($kind in $DECL_KINDS) $"prev-of ($target): nothing records a '($kind)'"
    $prev | where kind == $kind and target == $target | get --optional 0
}

def now-ns []: nothing -> int { date now | into int }

def out-key [kind: string, target: string]: nothing -> string {
    assert ($kind !~ '\t') $"out-key: a tab in the kind of ($target)"
    assert ($target != "") $"out-key: a ($kind) without a target"
    $"($kind)\t($target)"
}

def action [module: string, kind: string, target: string, reason: string, decl: any, before: any, after: any]: nothing -> record {
    assert ($kind in $ACTION_KINDS) $"action of ($module) on ($target): apply-module knows no '($kind)'"
    assert ($module != "") $"action ($kind) on ($target): of no module"
    assert ($kind != skip or $reason == "") $"action of ($module): skips ($target) for a reason: ($reason)"
    {module: $module, kind: $kind, target: $target, reason: $reason, decl: $decl, before: $before, after: $after}
}

# Folds merge decls on one file into one, else the last wins; a fold takes at most one distinct --then.
def fold-merges [decls: list<record>]: nothing -> list<record> {
    let dup = $decls | where kind in [json ini] | group-by target | items {|t, g| if ($g | length) > 1 { $t } } | compact
    if ($dup | is-empty) { return $decls }
    let first = $decls | enumerate | where item.kind in [json ini] and item.target in $dup
        | group-by {|r| $r.item.target } | items {|_, g| $g.0.index }

    let folded = $decls | enumerate | each {|r|
        let d = $r.item
        if $d.kind not-in [json ini] or $d.target not-in $dup { return $d }
        if $r.index not-in $first { return null }
        let g = $decls | where kind in [json ini] and target == $d.target
        let thens = $g | get then | where { is-not-empty } | uniq

        if ($thens | length) > 1 { error make {msg: $"($d.target): merges with different --then, one file runs one: ($thens | to nuon)"} }

        $d | update edits ($g | each { $in.edits } | flatten) | update then ($thens | get --optional 0 | default [])
    } | compact
    let edits_count = {|ds| $ds | where kind in [json ini] | each { $in.edits | length } | math sum }
    assert ((do $edits_count $folded) == (do $edits_count $decls)) $"fold-merges: an edit lost among ($dup | str join ' ')"
    let merged = $folded | where kind in [json ini] | get target
    assert equal $merged ($merged | uniq) "fold-merges: a file still merged twice"
    $folded
}

# Whether a unit's enablement state now satisfies want: disabled is any state but enabled.
export def unit-state-holds [want: string, now: any]: nothing -> bool {
    assert ($want in [enabled disabled masked]) $"unit-state-holds: no unit state '($want)' to want"
    if $want == "disabled" { $now != "enabled" } else { $now == $want }
}

export def mode-normal [mode: any]: nothing -> any {
    assert ($mode == null or ($mode | into string) =~ '^[0-7]+$') $"mode-normal: ($mode) is not octal"
    if $mode == null { null } else { $mode | str trim --left --char "0" }
}

def link-stale [obs: record, target: string, repo: string]: nothing -> bool {
    # without one every absolute link would start with it and read as dot's own
    assert ($repo =~ '^/.') $"link-stale ($target): '($repo)' is no repo"
    $obs.type == symlink and (
        ([$repo $SYSTEM_STATE] | any {|dir| $obs.link | str starts-with $"($dir)/" }) or not ($target | path exists)
    )
}

# What an apply does to a declared file: obs on disk, want the content's hash, recorded the hash it last wrote.
def file-classify [obs: record, want: string, recorded: any, generated: bool, stale_link: bool, force: bool, mode: any = null]: nothing -> record {
    assert (($want | str length) == $SHA256_HEX_LENGTH) $"file-classify: '($want)' is no sha256"
    assert ($obs.type != $UNREADABLE) "file-classify: what cannot be read is neither drift nor missing"
    let c = {|kind, reason, preserve| {kind: $kind, reason: $reason, preserve: $preserve} }

    if $obs.type == "" {
        do $c create "missing" false
    } else if $stale_link {
        do $c update "a link of the old linked form" false
    } else if $obs.type == file and $obs.hash == $want {
        if $mode != null and (mode-normal ($obs.mode? | default $mode)) != (mode-normal $mode) {
            do $c update "mode changed" false
        } else if $recorded == $want { do $c skip "" false } else { do $c record "already this content" false }
    } else if $obs.type == file and (($generated and $recorded != null) or $recorded == $obs.hash) {
        # --generated skips the drift check, not the takeover of a file dot never wrote
        do $c update "changed in the module" false
    } else if $recorded == null {
        do $c update "not the dotfiles' own yet: preserved aside" true
    } else if $force {
        do $c update "drift, forced: preserved aside" true
    } else {
        do $c drift "changed since the last apply" false
    }
}

# A recorded output's state without evaluating its module: changed, missing or null.
export def output-file-state [output: record, obs: record, repo: string, written: any = null]: nothing -> any {
    assert ($output.hash? != null) $"output-file-state: ($output.target) was recorded without a hash"
    if $written != null and $obs.hash? == $written { return null }
    if $obs.hash? == $UNREADABLE { return null }
    let c = file-classify $obs $output.hash $output.hash ($output.generated? | default false) (link-stale $obs $output.target $repo) false
    match $c.kind { "drift" => "changed", "create" => "missing", _ => null }
}

def merge-read [obs: record, target: string]: nothing -> string {
    if $obs.type? not-in [file symlink] { return "" }
    try { open --raw $target } catch { "" }
}

export def action-recorded [d: record]: nothing -> bool {
    $d.creates? != null or $d.key? != null or ($d.done? | default false) or ($d.undo? | default [] | is-not-empty)
}

# A recorded exec or step is done once --done holds, or once each --creates and --key it gives holds.
def action-done [d: record, last: any]: nothing -> bool {
    assert ($d.kind in [exec step]) $"action-done: a ($d.kind) is held against the disk, not against evidence"
    if ($d.done? | default false) { return true }

    let evidence = [
        (if $d.creates? != null { $d.creates | path exists })
        (if $d.key? != null { $last.key? == $d.key })
    ] | compact

    ($evidence | is-not-empty) and ($evidence | all { $in })
}

# The json keys a module sets, {id target path}: from its declarations' edits or its recorded outputs' keys.
export def json-claims [id: string, items: list<record>]: nothing -> list<record> {
    assert ($id != "") "json-claims: keys of no module"
    let claims = $items | where kind? == json | each {|i|
        $i.edits? | default ($i.keys? | default []) | each {|k| {id: $id, target: $i.target, path: $k.path} }
    } | flatten
    assert ($claims | all { $in.path | is-not-empty }) $"json-claims ($id): claims a whole document"
    $claims
}

# prev: the module's recorded outputs; seen: observe's; recorded: every hash dot wrote; targets, keys: what other modules
# hold ({id target path} per json key), so an orphan of theirs is forgotten.
const PLAN_DEFAULTS = {prev: [], seen: {paths: {}, units: {}}, recorded: {}, repo: "", force: false, targets: [], keys: []}

# Undos of orphaned actions, declarations against disk, then the other orphans (disables and unmasks first).
# options lies over PLAN_DEFAULTS.
export def plan-module [id: string, decls: list<record>, options: record]: nothing -> list<record> {
    let unknown = $options | columns | where $it not-in ($PLAN_DEFAULTS | columns)
    assert ($unknown | is-empty) $"plan-module ($id): no option ($unknown | str join ', ')"
    let options = $PLAN_DEFAULTS | merge $options
    assert ($options.repo | is-not-empty) $"plan-module ($id): planned without a repo"
    assert ($id != "") "plan-module: declarations of no module"
    let prev = $options.prev
    let seen = $options.seen

    let hidden = $decls | where kind == unreadable

    if ($hidden | is-not-empty) {
        if (is-admin) { error make {msg: $"root-decides ($hidden.target | str join ', ') as root, which reads every path"} }
        return ($hidden | each {|d| action $id unreadable $d.target $UNREADABLE_REASON $d null null })
    }

    let wanted = (fold-merges $decls) | each {|d|
        let obs = $seen.paths | get --optional $d.target
        if $obs.hash? == $UNREADABLE { return (action $id unreadable $d.target $UNREADABLE_REASON $d null null) }
        # a unit file's failed daemon-reload is owed without any --then
        let unfinished = (prev-of $prev $d.kind $d.target).then_failed? | default false
        let then_failed = ($d.then | is-not-empty) and $unfinished

        match $d.kind {
            "file" => {
                let want = if $d.content != null { $d.content | hash sha256 } else { open --raw $d.source | hash sha256 }
                let written = $options.recorded | get --optional $d.target

                let rec = if $written != null and $obs.hash? == $written { $written } else {
                    (prev-of $prev file $d.target).hash? | default $written
                }

                let c = file-classify $obs $want $rec $d.generated (link-stale $obs $d.target $options.repo) $options.force $d.mode
                let before = match $obs.type { "" => null, "symlink" => $obs.link, _ => $obs.hash }

                let c = if $c.kind != "skip" or not $unfinished { $c } else { {kind: record, reason: $UNFINISHED_REASON, preserve: false} }
                action $id $c.kind $d.target $c.reason (if $c.preserve { $d | insert preserve true } else { $d }) $before $want
            }
            "link" => {
                if $obs.type == symlink and $obs.link == $d.source {
                    let kind = if $unfinished { "record" } else { "skip" }
                    action $id $kind $d.target (if $unfinished { $UNFINISHED_REASON } else { "" }) $d $obs.link $d.source
                } else if $obs.type == "" or (link-stale $obs $d.target $options.repo) {
                    action $id create $d.target "missing" $d $obs.link $d.source
                } else if $obs.type == file and ($d.source | path exists) and $obs.hash == (open --raw $d.source | hash sha256) {
                    action $id update $d.target "a copy of the source" $d $obs.hash $d.source
                } else if $obs.type == file and (prev-of $prev file $d.target).hash? == $obs.hash {
                    action $id update $d.target "a copy the dotfiles wrote" ($d | insert preserve true) $obs.hash $d.source
                } else if $obs.type == file and $d.target not-in ($prev | where kind in [file link] | get target) {
                    action $id update $d.target "not the dotfiles' own yet: preserved aside" ($d | insert preserve true) $obs.hash $d.source
                } else if $obs.type == symlink and (prev-of $prev link $d.target).source? == $obs.link {
                    action $id update $d.target "changed in the module" $d $obs.link $d.source
                } else if $options.force {
                    action $id update $d.target "drift, forced: preserved aside" ($d | insert preserve true) $obs.hash $d.source
                } else {
                    action $id drift $d.target "not the dotfiles' own" $d $obs.hash $d.source
                }
            }
            "json" => {
                # known: the keys dot set with what they held before
                let last = prev-of $prev json $d.target
                let known = $last.keys? | default []
                # a key dropped here that another module sets now is its: restoring it would undo that module's merge
                let held = $options.keys | where id != $id and target == $d.target | get path
                let drop = $known | where path not-in $d.edits.path and path not-in $held
                let d = $d | insert known $known | insert drop $drop
                let raw = merge-read $obs $d.target
                let current = if ($raw | str trim | is-empty) { {} } else { try { $raw | from json } catch { null } }

                if $current == null { return (action $id merge $d.target "not valid json now, read again at apply" $d $obs.hash? null) }
                let merged = $current | json-keys-restore $drop | json-edits-apply $d.edits

                if $then_failed { action $id merge $d.target "its --then failed last time" $d $obs.hash null
                } else if $merged == $current and ($raw | is-not-empty) { action $id skip $d.target "" $d null null
                } else { action $id merge $d.target "keys differ" $d $obs.hash null }
            }
            "ini" => {
                let raw = merge-read $obs $d.target
                let merged = $d.edits | reduce --fold $raw {|e, text| $text | ini-apply $e.values $e.missing_only }

                if $merged == $raw and not $then_failed { action $id skip $d.target "" $d null null } else {
                    let reason = if $merged == $raw { "its --then failed last time" } else { "keys differ" }
                    action $id merge $d.target $reason ($d | update content $merged) $obs.hash null
                }
            }
            "unit" => {
                let state = $seen.units | get --optional $d.target | default "not-found"
                let verb = match $d.state { "enabled" => "enable", "disabled" => "disable", "masked" => "mask" }
                # is-enabled says nothing of a start: only the record of a failed one asks again, so a unit stopped by hand stays
                let start_owed = $d.now and $unfinished
                if not (unit-state-holds $d.state $state) { action $id $verb $d.target $state $d $state $d.state
                } else if $start_owed { action $id $verb $d.target $UNIT_UNFINISHED_REASON $d $state $d.state
                } else { action $id skip $d.target "" $d $state $state }
            }
            "exec" | "step" => {
                let last = prev-of $prev $d.kind $d.target
                if (action-done $d $last) { action $id skip $d.target "" $d null null } else { action $id $d.kind $d.target "" $d null null }
            }
        }
    }
    let unplanned = $decls | where kind != unreadable | where {|d| $d.target not-in ($wanted | compact | get target) } | get target
    assert ($unplanned | is-empty) $"plan-module ($id): no action for ($unplanned | str join ' ')"
    let refused = if $options.force { $wanted | where kind == drift | get target } else { [] }
    assert ($refused | is-empty) $"plan-module ($id): forced, and still drifts on ($refused | str join ' ')"

    let targets = $decls.target

    let orphans = $prev | where target not-in $targets | each {|o|
        let obs = $seen.paths | get --optional $o.target | default {type: "", hash: null, link: null}
        let claimed = $o.target in $options.targets

        if $claimed and $o.kind in [file link unit] { return (action $id forget $o.target "another module or verb holds it now" $o null null) }
        if $obs.hash? == $UNREADABLE { return (action $id unreadable $o.target $UNREADABLE_REASON $o null null) }
        # a removal whose --then failed or never ran is removed again, a no-op that reruns it
        let then_failed = ($o.then? | default [] | is-not-empty) and ($o.then_failed? | default false)
        # the original that removal put back holds the target now: the removal is done, only its --then is owed
        let restored = ($o.aside? | default null) != null and not ($o.aside | path exists)
        let then_owed = $then_failed and ($obs.type == "" or $restored)

        match $o.kind {
            "file" => {
                if $then_owed { action $id remove $o.target "its --then failed last time" $o $o.hash null
                } else if $obs.type == "" { action $id forget $o.target "already gone" $o null null
                } else if $obs.hash == $o.hash { action $id remove $o.target "no longer declared" $o $o.hash null
                } else { action $id drift $o.target "no longer declared, changed since: left in place" $o $obs.hash null }
            }
            "link" => {
                if $obs.type == symlink and $obs.link == $o.source { action $id remove $o.target "no longer declared" $o $o.source null
                } else if $then_owed { action $id remove $o.target "its --then failed last time" $o $o.source null
                } else { action $id forget $o.target "not the link it was" $o null null }
            }
            "unit" => {
                # systemctl disable and unmask fail on a unit gone with its package: nothing is left to undo
                let state = $seen.units | get --optional $o.target | default "not-found"

                # an unknown state keeps the record: forgetting it would leave the unit enabled for good
                if $state == $UNREADABLE { return (action $id unreadable $o.target "systemctl could not say its state" $o null null) }

                match $o.state {
                    "enabled" if $state not-in [not-found disabled] => {
                        action $id disable $o.target "no longer declared" ($o | insert now true) enabled null
                    }
                    "masked" if $state in [masked masked-runtime] => (action $id unmask $o.target "no longer declared" $o masked null)
                    _ => (action $id forget $o.target $"no longer declared, ($state) now" $o null null)
                }
            }
            "json" => {
                # a key another module sets on the same file is its now: per key, a shared file (mcp-servers) is no claim
                let held = $options.keys | where id != $id and target == $o.target | get path
                let restorable = $o.keys? | default [] | where {|k| not ($k.before.unknown? | default false) and $k.path not-in $held }

                # a file gone has no keys to give back: unmerging would write it again
                if ($restorable | is-empty) or $obs.type == "" { action $id forget $o.target "no longer declared" $o null null } else {
                    action $id unmerge $o.target "no longer declared: dot's keys go back" ($o | update keys $restorable) null null
                }
            }
            "exec" | "step" => {
                if ($o.undo? | default [] | is-empty) { action $id forget $o.target "no longer declared" $o null null } else {
                    action $id undo $o.target "no longer declared" $o null null
                }
            }
            _ => null
        }
    } | compact

    # an undo goes first: a versioned action's new name orphans the old one, and its undo frees what the new one takes
    ($orphans | where kind == undo) ++ $wanted ++ ($orphans | where kind != undo | sort-by {|a| if $a.kind in [disable unmask] { 0 } else { 1 } })
}

# Removes emptied parent dirs; stops at a non-empty dir, a link, home or a dir a package owns.
def prune-parents [start: path]: nothing -> nothing {
    assert ($start | str starts-with "/") $"prune-parents: ($start) depends on the working directory"
    mut dir = $start

    while $dir != $nu.home-dir and $dir != "/" and (path-kind $dir) == "dir" and (try { ls --all $dir | is-empty } catch { false }) {
        if (succeeds pacman -Qo $dir) { break }
        try { rm $dir } catch { break }
        $dir = $dir | path dirname
    }
}

def write-file [a: record]: nothing -> nothing {
    let d = $a.decl
    assert ($d.target | str starts-with "/") $"write-file: ($d.target) depends on the working directory"
    assert (($d.content == null) != ($d.source == null)) $"write-file ($d.target): wants its content or a source, one of them"
    assert ($d.source != $d.target) $"write-file ($d.target): its own source"
    dir-create ($d.target | path dirname)
    # the pid in the name: a second run writing the same target must not take over a half-written temp
    let tmp = $"($d.target).dot-new.($nu.pid)"
    if (path-kind $tmp) != "" { rm $tmp }

    try {
        # 600 before any content: save and cp keep an existing file's mode, so a secret never sits umask-readable
        ^install -m 600 /dev/null $tmp
        if $d.content != null { $d.content | save --force --raw $tmp } else { ^cp $d.source $tmp }
        ^chmod $d.mode $tmp

        if ($d.inplace? | default false) and (path-kind $d.target) == "file" {
            file-replace-in-place $tmp $d.target $d.mode
        } else {
            ^mv -fT $tmp $d.target
        }
    } catch {|e|
        # its name holds this run's pid, so no later run would clear it
        rm --force $tmp
        $e.raw
    }
    assert ((path-kind $d.target) == file) $"write-file: no file at ($d.target) after its write"
}

# What a target holds now as a plan's before does: a file's hash, a link's text, null for neither.
def target-content [target: path]: nothing -> any {
    assert ($target | str starts-with "/") $"target-content: ($target) depends on the working directory"
    match (path-kind $target) {
        "file" => (open --raw $target | hash sha256)
        "symlink" => (^readlink $target | str trim --right --char "\n")
        _ => null
    }
}

# Whether something wrote a create's or update's target since its plan; the plan already decided for what it saw.
def target-edited [a: record]: nothing -> bool {
    assert ($a.kind in [create update]) $"target-edited: a ($a.kind) of ($a.target) writes no file"
    # a preserving action keeps what is there anyway; a --generated file's other writers are dot's own verbs or the app
    if ($a.decl.preserve? | default false) or ($a.decl.generated? | default false) { return false }
    let now = target-content $a.target
    assert ($now != "") $"target-edited: ($a.target) is there and holds nothing a plan records"
    $now != null and $now != $a.before and $now != $a.after
}

def home-short []: path -> string {
    let file = $in
    let home = $nu.home-dir
    if ($file | str starts-with $"($home)/") { $"~/($file | path relative-to $home)" } else { $file }
}

# A command of an action, bounded by timeout, as {output, pending}; --pending: EXIT_PENDING waits, last line why.
def action-command [a: record, dir: path, what: string, argv: list<string>, timeout: duration, --pending]: nothing -> record {
    assert ($argv | is-not-empty) $"action-command ($what): no command"
    assert ($timeout > 0sec) $"action-command ($what): a timeout of ($timeout)"
    let out = do { cd $dir; command-stream $"($a.module) ($a.target)" $argv $timeout }
    if $out.timed_out { error make {msg: $"`($what)` timed out after ($timeout)"} }

    if $pending and $out.exit_code == $EXIT_PENDING {
        return {output: $out.output, pending: ($out.output | lines | where ($it | str trim) != "" | last | default "pending")}
    }

    if $out.exit_code != 0 { error make {msg: (cause-text (cause-from-output $what $out.exit_code $out.output))} }
    {output: $out.output, pending: null}
}

# nu -c ends on a failed external with its exit code alone: the step prints the error, its call and line, itself.
def run-step [a: record, dir: path]: nothing -> record {
    # it goes into nu -c as code
    assert ($a.target =~ '^[\w-]+$') $"run-step: '($a.target)' is no command's name"
    let step = $"($a.target) ($a.decl.argv | each { to nuon } | str join ' ')"
    let call = ($"use ($dir | to nuon) [($a.target)]; try { ($step) } catch {|e| "
        + "print --stderr $e.rendered; exit ($e.exit_code? | default 1) }")
    let timeout = $a.decl.timeout? | default (bound-env $STEP_TIMEOUT_ENV $STEP_TIMEOUT)
    action-command $a $dir $"step ($a.target)" [(nu-bin) --no-config-file -I $LIB_DIR -c $call] $timeout --pending
}

# A unit verb retried once: a sibling module's daemon-reload running at the same moment fails it.
def systemctl-retry [scope: string, ...args: string]: nothing -> nothing {
    assert ($scope in $SCOPES) $"systemctl-retry: systemctl has no --($scope)"
    let verb = $args | get --optional 0
    assert ($verb in $SYSTEMCTL_VERBS) $"systemctl-retry: ($verb) is not safe to run twice"
    if not (succeeds systemctl $"--($scope)" ...$args) {
        sleep $SYSTEMCTL_RETRY_WAIT
        ^systemctl $"--($scope)" ...$args
    }
}

# Each distinct --then once per module run, after every action, a removal's too unless its argv names the removed
# file; a failed one fails its actions so the next apply reruns.
def then-run [outcomes: list<record>, dir: path]: nothing -> list<record> {
    let candidates = $outcomes | where {|o|
        ($o.ok and $o.pending? == null and ($o.decl.then? | default [] | is-not-empty)
            and $o.kind in [create update record merge exec remove]
            and not ($o.kind == "remove" and $o.target in $o.decl.then))
    }

    # a removed module's own dir is gone, and its removals' --then runs from the state dir like an undo; one that loads
    # that dir (then-step) can never run again, so it is dropped with a note instead of failing every apply
    let gone = not ($dir | path exists)
    let loads_gone = {|then| $gone and ($then | any {|arg| $arg | str contains ($dir | to nuon) }) }
    for then in ($candidates | get decl.then | uniq | where {|then| do $loads_gone $then }) {
        log-note $"then (argv-text $then) skipped: it loads the removed module's dir" {
            module: ($candidates | first | get module), target: (argv-text $then)
        }
    }
    let hooked = $candidates | where {|o| not (do $loads_gone $o.decl.then) }
    let thens = $hooked | get decl.then | uniq
    let dir = if $gone { state-dir } else { $dir }

    let ran = $thens | reduce --fold $outcomes {|then, acc|
        let a = $hooked | where decl.then == $then | last
        let result = try {
            {output: (action-command $a $dir (argv-text $then) $then $THEN_TIMEOUT).output, error: null}
        } catch {|e| {output: "", error: (cause-text (cause-from-error $e))} }

        log-record (if $result.error == null { "DEBUG" } else { "ERROR" }) $"then (argv-text $then)" {
            module: $a.module, kind: then, target: (argv-text $then), ms: 0, outcome: ($result.error | default ok)
        }

        $acc | each {|o|
            if $o not-in $hooked or $o.decl.then != $then { $o } else if $result.error != null {
                $o | merge {ok: false, error: $"its --then failed: ($result.error)", then_failed: true}
            } else if $o.target == $a.target and $o.kind == $a.kind {
                $o | update output {|x| [$x.output $result.output] | where { is-not-empty } | str join "\n" }
            } else { $o }
        }
    }
    assert (($ran | length) == ($outcomes | length)) $"then-run: ($outcomes | length) outcomes went in, ($ran | length) came out"
    $ran
}

# locked.nu's <kind>-update under the merge lock, its output; verb names the action in the error.
def locked-update [kind: string, verb: string, args: record]: nothing -> record {
    assert ($kind in [json ini]) $"locked-update: no merge of a ($kind)"
    assert ($verb in [merge unmerge]) $"locked-update: ($verb) is no merge"
    assert ($verb == merge or ($args.drop? | default [] | is-not-empty)) $"locked-update: gives no key of ($args.file) back"
    let out = state-locked $"(state-dir)/json.lock" $"($kind)-update" $args | complete
    if $out.exit_code != 0 { error make {msg: $"($kind) ($verb) exited ($out.exit_code): (error-brief $out.stderr)"} }
    $out
}

# An action's result: a plain success with fields over it.
def outcome [fields: record]: nothing -> record {
    let plain = {ok: true, pending: null, error: null, aside: null, output: "", hash: null, at: null, keys: null}
    let unknown = $fields | columns | where $it not-in ($plain | columns)
    assert ($unknown | is-empty) $"outcome: nothing reads ($unknown | str join ' ')"
    let outcome = $plain | merge $fields
    assert ($outcome.ok == ($outcome.error == null)) $"outcome: ok is ($outcome.ok) with the error '($outcome.error)'"
    assert ($outcome.ok or $outcome.pending == null) $"outcome: failed and pending at once: ($outcome.pending)"
    $outcome
}

# One outcome per action; a failure stays with its action.
export def apply-module [actions: list<record>, dir: path, scope: string]: nothing -> list<record> {
    assert ($scope in $SCOPES) $"apply-module: systemctl has no --($scope)"
    assert ($dir | str starts-with "/") $"apply-module: ($dir) depends on the working directory"
    let modules = $actions.module | uniq
    assert (($modules | length) <= 1) $"apply-module: actions of several modules, their directory is one: ($modules | str join ' ')"
    let unreadable = $actions | where kind == unreadable | each {|a|
        log-record "ERROR" $"unreadable ($a.target)" {module: $a.module, kind: $a.kind, target: $a.target, ms: 0, outcome: $a.reason}
        $a | merge (outcome {ok: false, error: $a.reason}) | insert ms 0
    }

    # new files before changed ones: a live reader never sees a reference to a missing file
    let file_write = {|a| $a.kind in [create update] and $a.decl.kind? != "link" }
    let hooked = {|a| $a.decl.then? | default [] | is-not-empty }

    let ordered = $actions | where kind not-in [skip drift unreadable] | chunk-by $file_write
        | each {|run|
            if not (do $file_write $run.0) { $run } else {
                let plain = $run | where {|a| not (do $hooked $a) }
                # a write with a --then (a restart) goes last, after every file of its run it may need
                ($plain | where kind == create) ++ ($plain | where kind == update) ++ ($run | where {|a| do $hooked $a })
            }
        }
        | flatten
    let due = $actions | where kind not-in [skip drift] | length
    assert (($ordered | length) + ($unreadable | length) == $due) $"apply-module: ordering lost one of ($due) actions"

    # pipeline-apply's --timeout cancels a module through this marker: a killed job's try would otherwise go on
    let cancel = $env.DOT_CANCEL_FILE? | default ""
    let recorded = if ($ordered | any { $in.kind == "merge" }) { recorded-hashes } else { {} }
    # what a download waits with, null online; asked only by a module that downloads
    let offline = if ($ordered | any { $in.kind in [exec step] and $in.decl.network? == true }) { network-offline } else { null }

    let unit_root = unit-dir
    # record too: a unit whose earlier reload failed is on disk already, so it comes back as record and still needs one
    let unit_write = {|a| $a.kind in [create update record] and ($a.target | str starts-with $unit_root) }
    # a removed drop-in's --then (a restart) must see the unit without it; a removed unit file reloads after its --then,
    # which may still stop the unit while systemd knows it
    let dropin_gone = {|a| $a.kind == "remove" and ($a.target | str starts-with $unit_root) and ($a.target | path dirname | str ends-with ".d") }
    let unit_change = {|a| (do $unit_write $a) or (do $dropin_gone $a) }
    # one daemon-reload for a row of unit files and drop-ins, before the next other action or the --then hooks see them;
    # a failed one fails the changes it covered, so the next apply reloads before their --then hooks
    let reload_pending = {|acc|
        if ($acc.unreloaded | is-empty) { $acc } else {
            let error = try { systemctl-retry $scope daemon-reload; null } catch {|e| cause-text (cause-from-error $e) }
            let outcomes = if $error == null { $acc.outcomes } else {
                $acc.outcomes | each {|o|
                    if $o.ok and (do $unit_change $o) and $o.target in $acc.unreloaded {
                        $o | merge {ok: false, error: $"daemon-reload failed: ($error)", then_failed: true}
                    } else { $o }
                }
            }
            $acc | merge {outcomes: $outcomes, unreloaded: []}
        }
    }

    let run = $ordered | reduce --fold {written: $recorded, outcomes: [], unreloaded: []} {|a, acc|
        let acc = if (do $unit_change $a) { $acc } else { do $reload_pending $acc }
        let start = date now

        let result = if $cancel != "" and ($cancel | path exists) {
            outcome {ok: false, error: "cancelled, the module timed out"}
        } else if $a.kind in [exec step] and $a.decl.requires? != null and not ($a.decl.requires | path exists) {
            outcome {pending: $"waits on ($a.decl.requires | home-short), not there yet"}
        } else if $a.kind in [exec step] and $a.decl.network? == true and $offline != null {
            outcome {pending: $offline}
        } else { try {
            match $a.kind {
                "create" | "update" => {
                    sync-guard $a.target --link=($a.decl.kind == "link")
                    let inplace = ($a.decl.inplace? | default false) and (path-kind $a.target) == "file"
                    let edited = target-edited $a
                    if $edited { log-note $"($a.target): changed while dot ran, that version is kept aside" {module: $a.module, target: $a.target} }
                    let aside = if $edited or ($a.decl.preserve? | default false) { preserve-aside $a.target --copy=$inplace } else { null }

                    if $a.decl.kind == "link" {
                        dir-create ($a.target | path dirname)
                        if (path-kind $a.target) == file { rm --force $a.target }
                        ^ln -sfnT $a.decl.source $a.target
                    } else {
                        write-file $a
                    }

                    let at = now-ns
                    {aside: $aside, hash: (if $a.decl.kind == "link" { null } else { $a.after }), at: $at}
                }
                "record" => { {hash: $a.after, at: (now-ns)} }
                "merge" => {
                    sync-guard $a.target
                    dir-create ($a.target | path dirname)
                    let last = $acc.written | get --optional $a.target

                    let args = if $a.decl.kind == "ini" { {file: $a.target, edits: $a.decl.edits} } else {
                        {
                            file: $a.target, edits: $a.decl.edits, recorded_sum: ($last | default "")
                            known: ($a.decl.known? | default []), drop: ($a.decl.drop? | default [])
                        }
                    }

                    let out = locked-update $a.decl.kind merge $args
                    let json = if $a.decl.kind == "json" { $out.stdout | lines | last | from json } else { null }
                    let owned = if $json != null { $json.owned } else {
                        $a.before != null and $a.before == $last and ($out.stdout | str contains changed)
                    }

                    let keys = if $json != null { {keys: $json.keys} } else { {} }

                    if $owned { {hash: (open --raw $a.target | hash sha256), at: (now-ns)} | merge $keys } else { $keys }
                }
                "unmerge" => {
                    sync-guard $a.target
                    locked-update json unmerge {file: $a.target, edits: [], recorded_sum: "", known: $a.decl.keys, drop: $a.decl.keys} | ignore
                    {}
                }
                "disable" => {
                    systemctl-retry $scope disable $a.target
                    # best effort: a stock unit with RefuseManualStop= refuses it, and the disable already happened
                    if ($a.decl.now? | default false) { do { ^systemctl $"--($scope)" stop $a.target } | complete | ignore }
                    {}
                }
                "enable" | "mask" => {
                    # systemctl enable refuses a masked unit
                    if $a.kind == "enable" and $a.before in [masked masked-runtime] { systemctl-retry $scope unmask $a.target }
                    systemctl-retry $scope $a.kind ...(flag now ($a.decl.now? | default false)) $a.target
                    {}
                }
                "unmask" => { systemctl-retry $scope unmask $a.target; {} }
                "step" => (run-step $a $dir)
                "remove" => {
                    # a target that is no longer what dot wrote (the original put back before a failed --then) stays
                    if ($a.decl.kind == "file" or (path-kind $a.target) != "") and (target-content $a.target) != $a.before {
                        {}
                    } else {
                        rm --force $a.target

                        # the original comes back into its dir; only a dir left empty is pruned
                        if ($a.decl.aside? | default null) != null and ($a.decl.aside | path exists) {
                            ^mv -n $a.decl.aside $a.target
                            # a drift a later --force or reset set aside stays, named here
                            let later = preserve-copies $a.target
                            if ($later | is-not-empty) { log-note $"($a.target): the original is back, later copies kept: ($later | str join ' ')" }
                        } else {
                            prune-parents ($a.target | path dirname)
                        }

                        {}
                    }
                }
                "forget" => { {} }
                "exec" => {
                    let timeout = $a.decl.timeout? | default (bound-env $STEP_TIMEOUT_ENV $STEP_TIMEOUT)
                    action-command $a $dir (argv-text $a.decl.argv) $a.decl.argv $timeout
                }
                # from the state dir: the module's own dir may be gone; with its tool gone too there is nothing to undo
                "undo" => {
                    if (which ($a.decl.undo | first) | is-empty) { {output: $"($a.decl.undo | first) is gone, nothing to undo"} } else {
                        action-command $a (state-dir) (argv-text $a.decl.undo) $a.decl.undo (bound-env $STEP_TIMEOUT_ENV $STEP_TIMEOUT)
                    }
                }
            }
            | outcome $in
        } catch {|e|
            let error = cause-text (cause-from-error $e)
            let remote = if $a.kind in [exec step] and $a.decl.network? == true { remote-pending $error } else { null }
            if $remote != null { outcome {pending: $remote} } else { outcome {ok: false, error: $error} }
        } }

        # systemctl enables before it starts: the unit may read enabled now, with only its start failed
        let owed = if not $result.ok and $a.kind in $NOW_KINDS and ($a.decl.now? | default false) { {then_failed: true} } else { {} }
        let ms = since-ms $start
        let outcome = if not $result.ok { $result.error } else if $result.pending != null { $"pending, ($result.pending)" } else { "ok" }

        log-record (if $result.ok { "DEBUG" } else { "ERROR" }) $"($a.kind) ($a.target)" {
            module: $a.module, kind: $a.kind, target: $a.target, ms: $ms, outcome: $outcome
        }

        {
            written: (if $result.hash != null { $acc.written | upsert $a.target $result.hash } else { $acc.written })
            outcomes: ($acc.outcomes | append ($a | merge $result | insert ms $ms | merge $owed))
            unreloaded: (if $result.ok and (do $unit_change $a) { $acc.unreloaded | append $a.target } else { $acc.unreloaded })
        }
    }

    let outcomes = then-run (do $reload_pending $run).outcomes $dir

    # a create, update, record or drop-in removal under unit_root was reloaded before anything after it ran
    let unit_gone = {|o| $o.ok and $o.kind not-in [create update record] and ($o.target | str starts-with $unit_root) and not (do $dropin_gone $o) }
    let error = if ($outcomes | any $unit_gone) {
        try { systemctl-retry $scope daemon-reload; null } catch {|e| cause-text (cause-from-error $e) }
    }
    # a failed one fails the removals it covered, so their records stay and the next apply reloads again
    let outcomes = if $error == null { $outcomes } else {
        $outcomes | each {|o| if (do $unit_gone $o) { $o | merge {ok: false, error: $"daemon-reload failed: ($error)"} } else { $o } }
    }

    let answered = $outcomes ++ $unreadable
    assert (($answered | length) == $due) $"apply-module: ($answered | length) outcomes for ($due) actions"
    $answered
}

# The first aside is the pre-takeover original; a later --force, reset or edit under a run only preserves a drift copy.
def aside-first [before: any, done: any]: nothing -> any {
    assert ($before == null or $done == null or $before.target? == $done.target?) "aside-first: the original of another target"
    let first = $before.aside?
    let later = $done.aside?
    assert ($first == null or ($first | str starts-with "/")) $"aside-first: ($first) depends on the working directory"
    assert ($later == null or ($later | str starts-with "/")) $"aside-first: ($later) depends on the working directory"
    if $first != null and ($first | path exists) { $first } else { $later | default $first }
}

def record-save [id: string, verb: string, input: string, outputs: list<record>]: nothing -> nothing {
    assert ($input != "" or ($outputs | is-not-empty)) $"record-save ($id): a record that says nothing"
    assert ($outputs | all { $in.kind? in $DECL_KINDS }) $"record-save ($id): an output the next plan could not read"
    let file = state-path $id $verb
    dir-create ($file | path dirname)
    {input: $input, run: ($env.DOT_RUN_ID? | default ""), time: (clock-now | format date "%+"), outputs: $outputs}
    | to nuon | save-atomic $file
    let kept = (state-read $id $verb).outputs | length
    assert ($kept == ($outputs | length)) $"record-save ($id): ($kept) of ($outputs | length) outputs read back from ($file)"
}

# What a run killed inside action would leave undone and unrecorded, null for nothing: its output, marked then_failed.
def output-ahead [a: record, prev: list<record>]: nothing -> any {
    assert ($a.kind in $ACTION_KINDS) $"output-ahead: apply-module runs no ($a.kind)"
    if $a.kind not-in ([create update record merge] ++ $NOW_KINDS) { return null }
    let before = prev-of $prev $a.decl.kind $a.target
    let bare = {kind: $a.decl.kind, target: $a.target, hash: null, at: null}

    if $a.kind in $NOW_KINDS {
        if not ($a.decl.now? | default false) { return null }
        return ($before | default ($bare | merge {state: $a.decl.state?}) | upsert then_failed true)
    }

    # a file without a record plans as one already written, which runs its --then
    if $a.kind != "merge" { return (if $before == null { null } else { $before | upsert then_failed true }) }
    let output = $before | default $bare | upsert then_failed true
    if $a.decl.kind == "ini" { return $output }

    # the before-values are gone from the file once the merge lands
    let raw = try { open --raw $a.target } catch { "" }
    let current = if ($raw | str trim | is-empty) { {} } else { try { $raw | from json } catch { null } }
    if $current == null { return null }
    let keys = (json-keys $current $a.decl.edits ($a.decl.known? | default [])) ++ ($a.decl.drop? | default [])
    assert ($a.decl.edits.path | all { $in in $keys.path }) $"output-ahead ($a.target): a key set without its before-value"
    $output | upsert keys $keys
}

# Records what actions are about to do before apply-module runs them: a run killed between a write and state-write would
# otherwise leave a --then or a start owed, or a json key's before-value lost, with nothing to tell the next one.
export def state-write-ahead [id: string, verb: string, actions: list<record>, prev: list<record>]: nothing -> nothing {
    assert ($actions | all { $in.module == $id }) $"state-write-ahead ($id): actions of another module"
    let ahead = $actions | each {|a| output-ahead $a $prev } | compact
    if ($ahead | is-empty) { return }
    let outputs = $prev ++ $ahead | each {|o| [(out-key $o.kind $o.target) $o] } | into record | values
    assert ($outputs | any { $in.then_failed? == true }) $"state-write-ahead ($id): nothing recorded as owed"
    record-save $id $verb "" $outputs
}

# A failed action keeps its previous output and clears the input hash, so it is planned again; a pending one too.
export def state-write [
    id: string, verb: string, input: string, actions: list<record>, outcomes: list<record>, prev: list<record>
]: nothing -> nothing {
    let strays = $outcomes.target | where $it not-in $actions.target
    assert ($strays | is-empty) $"state-write ($id): an outcome without its action: ($strays | str join ' ')"

    let unknown = $actions.decl.kind | uniq | where $it not-in $DECL_KINDS
    assert ($unknown | is-empty) $"state-write ($id): would forget every ($unknown | str join ' ')"
    let done = $outcomes | where {|o| $o.ok and $o.pending? == null } | each {|o| [(out-key $o.decl.kind $o.target) $o] } | into record
    let failed = $outcomes | where not ok | get target
    let removals_unhooked = $outcomes | where {|o| $o.kind == "remove" and ($o.then_failed? | default false) } | get target

    let kept = {|a|
        match $a.decl.kind {
            "exec" | "step" => ((action-recorded $a.decl) and $a.kind in [skip exec step])
            "file" | "link" | "unit" => {
                $a.kind not-in [remove forget unmask] and not ($a.kind == "disable" and $a.decl.state? != "disabled")
            }
            "json" | "ini" => ($a.kind in [merge skip])
            _ => false
        }
    }

    let owned = $actions | where {|a| do $kept $a } | each {|a|
        let before = prev-of $prev $a.decl.kind $a.target
        let o = $done | get --optional (out-key $a.decl.kind $a.target)

        if $a.decl.kind in [json ini] {
            # a merge that landed before its --then failed still carries its keys and hash: their before-values are kept
            let o = $o | default ($outcomes | where kind == merge and target == $a.target | get --optional 0)
            let output = if $o.hash? != null { {kind: $a.decl.kind, target: $a.target, hash: $o.hash, at: $o.at} } else { $before }
                | if $o.keys? != null { default {kind: $a.decl.kind, target: $a.target, hash: null, at: null} | upsert keys $o.keys } else { $in }

            # the merge may have landed before its --then failed: plan-module merges again until the --then ran
            if $a.target in $failed and ($a.decl.then | is-not-empty) {
                $output | default {kind: $a.decl.kind, target: $a.target, hash: null, at: null} | upsert then_failed true
            } else if $output == null { null } else {
                # a dropped key went back already, as after a merge; a run killed right after its merge still lists it
                $output | reject --optional then_failed
                | if $in.keys? == null { $in } else { update keys { where path in $a.decl.edits.path } }
            }
        } else if $a.kind == "skip" or $o != null {
            {
                kind: $a.decl.kind
                target: $a.target
                hash: (if $a.decl.kind == "file" { $a.after } else { null })
                mode: (if $a.decl.kind == "file" { $a.decl.mode? } else { null })
                generated: ($a.decl.generated? | default false)
                source: (if $a.decl.kind in [exec step] { $a.decl.creates } else { $a.decl.source })
                state: $a.decl.state?
                aside: (aside-first $before $o)
                at: (if $a.decl.kind != "file" { null } else { $o.at? | default ($before.at? | default 0) })
            }
            # a skip declared only --done (a locked secret) keeps the key and undo the run that did it recorded
            | if $a.decl.kind not-in [exec step] { $in } else if $a.kind == "skip" and $a.decl.key == null {
                merge {key: $before.key?, undo: (if ($a.decl.undo | is-empty) { $before.undo? | default [] } else { $a.decl.undo })}
            } else { merge {key: $a.decl.key, undo: $a.decl.undo} }
            # a removal runs the --then of the file it removes, which only this record still knows
            | if $a.decl.kind in [file link] and ($a.decl.then? | default [] | is-not-empty) { insert then $a.decl.then } else { $in }
        } else {
            # the write landed, only its --then, daemon-reload or --now start failed: the next plan owes it, and this record
            # alone knows the original of a file dot took over
            let landed = if $a.decl.kind == "exec" { null } else {
                $outcomes | where {|o| $o.target == $a.target and $o.decl.kind == $a.decl.kind and $o.then_failed? == true } | get --optional 0
            }

            if $landed == null { $before } else {
                {
                    kind: $a.decl.kind, target: $a.target, hash: ($landed.hash | default $before.hash?), mode: $a.decl.mode?
                    generated: ($a.decl.generated? | default false), source: $a.decl.source?, state: $a.decl.state?
                    aside: (aside-first $before $landed), at: ($landed.at | default $before.at?), then: $a.decl.then, then_failed: true
                }
            }
        }
    } | compact

    let file = state-path $id $verb
    let input = if ($failed | is-empty) { $input } else { "" }
    let outputs = $owned ++ ($prev | where target in $failed and target not-in $owned.target | each {|r|
        # a failed removal's --then failed or never ran: plan-module removes it again, which reruns it
        if $r.target in $removals_unhooked { $r | upsert then_failed true } else { $r }
    })

    # nothing owned and nothing converged reads as no record at all: a gone or unlinked module leaves none behind
    if $input == "" and ($outputs | is-empty) {
        rm --force $file
        record-dirs-prune ($file | path dirname)
        return
    }

    record-save $id $verb $input $outputs
}

# Removes dir and its parents up to the records root while they are empty.
def record-dirs-prune [dir: path]: nothing -> nothing {
    let root = state-dir | path join modules
    assert ($dir | str starts-with $root) $"record-dirs-prune: ($dir) is not under ($root)"
    mut dir = $dir
    while ($dir | str starts-with $"($root)/") and ($dir | path exists) and (ls --all $dir | is-empty) {
        rm $dir
        $dir = $dir | path dirname
    }
}
