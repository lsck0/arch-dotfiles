#!/usr/bin/env -S nu --no-config-file
# dot plan, apply, status and set apart from the whole CLI: closure calls cost per command parsed; help is in dot-cli.nu.

use std/assert
const REPO = path self ../..
use log.nu *
use cli.nu [build guarded flag rows-out argv-words]
use usage.nu [counted die command-table words-misuse]
use modules.nu [modules-graph modules-packages modules-known modules-discover]
use pipeline.nu [pipeline-load pipeline-plan]
use ledger.nu [packages-convergence]
use migrate.nu [migrations-pending]
use preserve.nu [preserve-report]
use doctor.nu [doctor-run doctor-checks]
use state.nu [admin ADMIN_GROUP]
use platform.nu [PLATFORM_TARGET platform-target platform-load]
use options.nu [option-target-parse option-value-parse]
use set.nu [options-list option-target-check option-write option-apply platform-list platform-write platform-apply]
use run.nu [
    plan-print theme-plan log-tee-pipeline apply-finish apply-run user-locked install-run link-run user-packages-undeclared
    pending-read managed-drift
]

# the job message tags of dot plan's package reports: the other layer's and the planned layer's
const PLAN_OTHER_TAG = 1
const PLAN_OWN_TAG = 2

def main []: nothing -> nothing { help main }

# What a module waits for, a group it waits for whole as <group>/*: base alone is some thirty ids on every row.
def after-short [after: list<string>, groups: table]: nothing -> list<string> {
    assert ($groups | all { $in.ids | is-not-empty }) $"after-short: an empty group reads as waited for whole: ($groups | to nuon)"
    let whole = $groups | where {|g| $g.ids | all { $in in $after } }
    let short = ($whole | each { $"($in.group)/*" }) ++ ($after | where $it not-in ($whole.ids | flatten))
    assert (($short | length) <= ($after | length)) $"after-short: ($short | length) entries for ($after | length) modules"
    $short
}

# What dot plan reports of a layer's undeclared packages: pacman for system, flatpak and nix for user.
def packages-report [ctx: record]: nothing -> record {
    assert ($ctx.layer in [system user]) $"packages-report: no layer '($ctx.layer)'"
    let declared = with-env {DOT_LAYER: $ctx.layer} { modules-packages $ctx.modules $ctx.platform }

    if $ctx.layer == "system" {
        let remove = (packages-convergence $declared.pacman $ctx.platform.packages_keep).remove
        assert ($remove | all { $in not-in $declared.pacman }) $"packages-report: a declared package would go: ($remove | str join ' ')"
        {layer: system, remove: $remove}
    } else if ($declared.incomplete | is-not-empty) {
        {layer: user, incomplete: $declared.incomplete, undeclared: null}
    } else {
        {layer: user, incomplete: [], undeclared: (user-packages-undeclared $declared $ctx.platform)}
    }
}

# The flatpak and nix apps no module declares, from packages-report's user half.
def undeclared-print [user: record]: nothing -> nothing {
    if ($user.incomplete | is-not-empty) {
        print $"flatpak and nix: dot apply --packages removes none, these modules declare none: ($user.incomplete | str join ' ')"
        return
    }

    let undeclared = $user.undeclared
    assert ($undeclared != null) "undeclared-print: every module declared its packages, but nothing was compared"

    for kind in [flatpak nix] {
        let diff = $undeclared | get $kind
        assert ($diff.dropped | all { $in not-in $diff.by_hand }) $"undeclared-print: ($kind) app both dropped and by hand"

        if ($diff.dropped | is-not-empty) {
            print $"($kind), declared by no module any more: ($diff.dropped | str join ' ')"
            print "  dot apply --packages removes them after a yes"
        }

        if ($diff.by_hand | is-not-empty) {
            print $"($kind), installed by hand, declared by no module \(($diff.by_hand | length)\): ($diff.by_hand | str join ' ')"
            print $"  dot apply --packages removes them after a yes, ($kind)_keep in the platform spares them"
        }
    }
}

def "main plan" [...mods: string, --system, --force, --order, --modules, --json]: nothing -> any {
    modules-known $REPO $mods
    let layer = if $system { "system" } else { "user" }
    let verb = if $system { "system" } else { "link" }

    if $order or $modules {
        return (guarded plan --read-only {
            let ctx = pipeline-load $REPO $layer

            let rows = if $order {
                let ran = $ctx.modules | where {|m| $verb in $m.verbs and $m.cfg.enable }
                let groups = $ran | where group != "" | group-by group | items {|group, members| {group: $group, ids: $members.id} }

                modules-graph $REPO $ran | select level id after
                | update after {|row| if $json { $row.after } else { after-short $row.after $groups } | str join " " }
            } else {
                $ctx.modules | each {|m|
                    let kind = if ($m.native | is-empty) { "packages" } else { "native" }
                    let packages = $m.meta.packages.pacman | length
                    {id: $m.id, kind: $kind, verbs: ($m.verbs | str join " "), enabled: $m.cfg.enable, packages: $packages}
                }
            }

            if $json { $rows | to json } else { $rows | rows-out }
        })
    }

    # the body hands back whether a module failed to plan: its exit comes after the guard, as status's does
    let failed = guarded plan --read-only {
        # read before pipeline-load switches DOT_LAYER: the pending list lives in the user's state
        let waiting = pending-read
        # once for both layers: after an edit it rereads every module
        let found = modules-discover $REPO (platform-load $REPO).groups
        assert ($found | is-not-empty) $"dot plan: no module under ($REPO)"
        assert ($PLAN_OTHER_TAG != $PLAN_OWN_TAG) "dot plan: one tag for both package reports, a job could answer for the other"
        # the package reports need nothing the plan decides, so both run in jobs beside it
        let other = if $system { "user" } else { "system" }

        job spawn {
            try { {report: (packages-report (pipeline-load $REPO $other --found $found))} } catch {|e| {error: $e.msg} }
            | job send 0 --tag $PLAN_OTHER_TAG
        } | ignore

        let planned_ctx = pipeline-load $REPO $layer --found $found

        job spawn {
            try { {report: (packages-report $planned_ctx)} } catch {|e| {error: $e.msg} } | job send 0 --tag $PLAN_OWN_TAG
        } | ignore

        let linked = pipeline-plan $planned_ctx $verb $mods $force
        # the theme pass an apply runs after the link pass: a theme verb's missing or changed outputs show too
        let themed = if $system { [] } else { (theme-plan $planned_ctx $linked $mods []).planned | insert label {|m| $"($m.id) theme" } }
        let planned = $linked ++ $themed
        plan-print $planned $verb $planned_ctx.modules $mods
        let failed = $planned | any { $in.error != null }

        let pending = migrations-pending $REPO $layer
        if ($pending | is-not-empty) { print $"migrations pending: ($pending.id | str join ' ')" }
        if ($waiting | is-not-empty) { print $"system part pending for: ($waiting | str join ' '); dot apply runs it" }

        let report = {|tag|
            let got = job recv --tag $tag
            if $got.error? != null { error make {msg: $got.error} }
            $got.report
        }

        let extra = do $report (if $system { $PLAN_OWN_TAG } else { $PLAN_OTHER_TAG })
        assert ($extra.layer == "system") $"dot plan: the ($extra.layer) layer's report read as pacman's"

        if ($extra.remove | is-not-empty) {
            print $"installed, declared by no module \(($extra.remove | length)\): ($extra.remove | str join ' ')"
            print "  dot apply --packages removes them after a yes"
        }

        let user = do $report (if $system { $PLAN_OTHER_TAG } else { $PLAN_OWN_TAG })
        assert ($user.layer == "user") $"dot plan: the ($user.layer) layer's report read as flatpak's and nix's"
        undeclared-print $user

        $failed
    }

    if $failed { exit 1 }
}

def "main apply" [...mods: string, --user, --system, --packages, --force, --yes, --no-system]: nothing -> nothing {
    if ($mods | is-not-empty) and $system { die --misuse "dot apply --system takes no modules: a module converges its user layer" }
    if $packages and ($mods | is-not-empty) { die --misuse "dot apply --packages takes no modules" }
    if $packages and $system and not $user { die --misuse "dot apply --packages runs both layers, or --user alone" }
    modules-known $REPO $mods
    if $no_system { $env.DOT_SYSTEM = "skip" }
    user-locked
    let one = if $user and $system { "" } else if $user or ($mods | is-not-empty) { "user" } else if $system { "system" } else { "" }
    assert ($one in ["" user system]) $"dot apply: no layer '($one)'"
    assert (($mods | is-empty) or $one == "user") $"dot apply: ($mods | str join ' ') would run layer '($one)'"

    if $packages {
        log-tee-pipeline install ([apply --packages] ++ (flag user ($one == "user")) ++ (flag yes $yes) ++ (flag force $force))

        let pending = guarded apply {
            let status = install-run ($one == "user") $yes true

            if $status != 0 {
                run-journal
                exit $status
            }

            $env.DOT_SYSTEM_PENDING? == true
        }

        if $pending { $env.DOT_SYSTEM_PENDING = true }
    }

    match $one {
        "user" => {
            guarded apply { link-run $mods $force --user-only | apply-finish $in }
        }
        "system" => {
            log-tee-pipeline config ([apply --system] ++ (flag force $force))

            guarded apply {
                if not (admin) { error make {msg: $"apply --system: the system layer is root's, and this login is not in ($ADMIN_GROUP)"} }
                apply-run true false $force | apply-finish $in
            }
        }
        _ => {
            log-tee-pipeline config ([apply] ++ (flag force $force))
            guarded apply { apply-run true true $force | apply-finish $in }
        }
    }
}

def status-head []: nothing -> record {
    let last = run-last-changed
    let records = if $last == null { [] } else { run-records $last }

    let run = if $last == null { "none" } else { $last | path basename | str replace ".jsonl" "" }
    assert ($run !~ '[/.]') $"status-head: ($run) is no run id"
    {
        generation: (^git -C $REPO log -1 --format=%s | str trim)
        build: (build)
        last_run: $run
        errors: ($records | where level in [ERROR PANIC] | length)
        migrations_pending: (migrations-pending $REPO user | get id)
        system_pending: (pending-read)
        preserved: (preserve-report)
    }
}

def "main status" [--brief, --json]: nothing -> nothing {
    # the body hands back whether a check failed: the run went through either way, so its exit comes after the guard
    let failed = guarded status --read-only {
        if $brief { return (doctor-run --brief) }
        let head = status-head
        let drift = managed-drift
        assert ($drift | all { ($in.pending | describe) == "bool" }) "dot status: a drifted file neither pending nor changed"

        if $json {
            let checks = doctor-checks
            let split = {
                drift: ($drift | where not pending | reject pending)
                pending_apply: ($drift | where pending | reject pending), checks: $checks
            }

            print ($head | merge $split | to json)
            return ($checks | any { $in.level == "FAIL" })
        }

        print $"($head.generation) at ($head.build.commit)(if $head.build.dirty { ', with edits' } else { '' })"
        print $"last run ($head.last_run), (counted $head.errors error)"
        if ($head.migrations_pending | is-not-empty) { print $"migrations pending: ($head.migrations_pending | str join ' ')" }
        if ($head.system_pending | is-not-empty) { print $"system part pending: ($head.system_pending | str join ' '); dot apply runs it" }
        $drift | where pending | each { print $"pending apply: ($in.target) \(($in.module), ($in.drift)\); dot apply puts it back" } | ignore
        $drift | where not pending | each {
            print $"changed since its apply: ($in.target) \(($in.module), ($in.drift)\); dot module adopt or apply --force"
        } | ignore
        print ""
        doctor-run
    }

    if $failed { exit 1 }
}

# options: all, a module's, one; a value sets it, --default resets it; platform[.<key>] the machine's platform keys
def "main set" [
    target?: string
    ...value: any  # read as the option's type (a string as typed, -1 a number), else nuon or json; validated, stored, applied
    --default    # reset it, the layer below applies
    --machine    # the platform's value, for a machine option
    --json       # with schema and live state, for the settings window
    --no-system  # only the user part, same as DOT_SYSTEM=skip; a root-owned file is still stored through root
]: nothing -> any {
    let spec = if $target != null { option-target-check $target }
    let given = $value | is-not-empty
    # argument shapes are misuse, checked before a run opens, so a typo is never the last run
    if ($value | length) > 1 { die --misuse "dot set <module>.<option> <value>: one value, quote a list" }
    if $default and $given { die --misuse "dot set --default takes no value" }
    let cell = if $target == null { null } else { platform-target $target }
    assert ($cell == null or $spec != null) $"dot set: ($target) reached a platform key without its spec"
    # option-target-check has no spec for a whole module or the platform
    let whole = $target != null and $spec == null
    if $whole and ($default or $given) { die --misuse $"dot set ($target).<key> <value>, or --default" }
    let write = $target != null and ($default or $given)
    # re-execs this command under the run lock, which inherits the environment: nothing below may change it before
    if $write { user-locked }
    # --no-system defers only the system apply; root's file still stores the value unless the caller set DOT_SYSTEM=skip
    $env.DOT_SET_ROOT_STORE = if $env.DOT_SYSTEM? == "skip" { "no" } else { "yes" }
    if $no_system { $env.DOT_SYSTEM = "skip" }

    guarded set --read-only=(not $write) {
        let value = $value | get --optional 0

        if $target == $PLATFORM_TARGET or $cell != null {
            if $json { return (platform-list true | to json --raw) }
            if $target == $PLATFORM_TARGET { return (platform-list false | rows-out) }
            if not ($default or $given) { return (platform-list false | where key == ($cell | str join ".") | first) }
            let parsed = if $default { null } else { option-value-parse $spec (value-text $value) }
            platform-apply $target (platform-write $cell $parsed)
            return
        }

        if $target == null or $whole {
            let rows = options-list $target $json
            return (if $json { $rows } else { $rows | rows-out })
        }

        let t = option-target-parse $target
        assert ($t != null) $"dot set: ($target) names no option and passed option-target-check"
        # --json lists, it never sets: an apply's progress would land in the json on stdout
        if $json and ($default or $given) { error make {msg: "dot set: --json lists options; set a value without it"} }
        if $json { return (options-list $t.mod true) }

        if not $default and not $given {
            return (options-list $t.mod false | where option == $t.key | first)
        }

        assert ($spec != null) $"dot set: ($target) has no spec to read its value by"
        let parsed = if $default { null } else { option-value-parse $spec (value-text $value) }
        option-apply $target (option-write $t.mod $t.key $parsed $machine --default=$default)
    }
}

# A dot set value's text: dot.nu hands it on as one json string, which nushell's own argv parse leaves alone; a value
# from a caller of this file directly comes as nushell typed it.
def value-text [value: any]: nothing -> any {
    let decoded = if ($value | describe) == "string" and ($value | str starts-with '"') { try { $value | from json } catch { null } }
    if ($decoded | describe) == "string" { $decoded } else { $value }
}

# runs before nushell's signature parse, so a mistyped flag gets dot's own message, not the parser's frame
let words = argv-words
if ($words | is-not-empty) {
    let misuse = words-misuse (command-table) $words []
    if $misuse != null { die --misuse $misuse }
}
