#!/usr/bin/env -S nu --no-config-file
# dot's command line; plan, apply, status and set only declare their help and completion here, pipeline-cli.nu runs them.

const REPO = path self ../..
const LIB = $REPO | path join scripts lib
use std/assert
use ($LIB | path join log.nu) *
use ($LIB | path join cli.nu) [guarded crash-retire theme-locked flag rows-out argv-words root-runner]
use ($LIB | path join usage.nu) [die command-table command-help words-misuse words-help]
use ($LIB | path join complete.nu) [module-ids option-keys option-values theme-names run-ids]
use ($LIB | path join state.nu) [state-dir module-records SYSTEM_STATE EXIT_ABORTED EXIT_PENDING admin]
use ($LIB | path join platform.nu) [platform-env]
use ($LIB | path join modules.nu) [modules-discover modules-packages modules-packages-each modules-eval modules-known VERB_WORK_TIMEOUT]
use ($LIB | path join pipeline.nu) [pipeline-load pipeline-plan pipeline-apply module-get]
use ($LIB | path join set.nu) [option-write]
use ($LIB | path join secrets.nu) [secret-is-plaintext]
use ($LIB | path join preserve.nu) [tty-confirm]
use ($LIB | path join ledger.nu) [packages-resolve PACKAGES_DENY]
use ($LIB | path join gate.nu) [gate-lint gate-tools gate-palette]
use ($LIB | path join bench.nu) [bench-run]
use ($LIB | path join vm.nu) [USER vm-test vm-scenario-names vm-destroy screenshot]
use ($REPO | path join configs base yubikey scripts yubikey.nu) [yubikey-init yubikey-seal yubikey-unlock yubikey-lock]
use ($REPO | path join configs base yubikey scripts audit.nu) [audit-run audit-rotated audit-drilled]
use ($REPO | path join configs core wallust scripts wallpaper.nu) [theme-set wallpaper-random wallpaper-pick]
use ($LIB | path join sync.nu) [sync-commit sync-can-sign sync-pull]
use ($LIB | path join run.nu) [
    failures-publish finish config-banner-clear pending-banner-clear system-allowed system-skipped pending-exit user-locked
    unlink-run system-part update-run log-tee INTERNAL PIPELINE_CLI
]
use ($LIB | path join system.nu) [RUN_ID]

const USAGE = "dot: this machine as code. `dot sync` brings it to what the repo
prescribes and records it

  sync [--no-push]                pull, migrate, install, apply, back up,
                                  commit the signed generation, push
  apply [mod...]                  converge now, no git: system layer, then user
                                  layer; modules: their user layer
    --user | --system             one layer
    --packages                    declared packages, flatpak and nix, then the
                                  apply; undeclared ones go after a yes
  plan [mod...]                   what an apply would do; --order the run
                                  order, --modules every module
  status [--brief|--json]         generation, pending work, failures, changed
                                  files, health checks, secrets
  set [mod[.key] [value]]         options: all, a module's, one; a value sets
                                  it, --default resets it, --machine for a
                                  machine option
  set platform[.key] [value]      the machine's platform file: hostname,
                                  label, groups, facts, packages
  theme [theme|wallpaper|random]  a theme by name, else a wallpaper under its
                                  own derived palette; fzf without one
  module adopt|reset <file>       a changed file: into the repo | back to the
                                  repo copy
  module unlink|remove|restore    a module: off | off, with --machine its
                                  packages too | its restore verb (app state)
  log [run] | explain <thing>     a run's records | who wrote a path, who
                                  declares a package
  secrets unlock|lock|init|seal|audit
  test lint|check|fmt             the static gates
  test bench [--only <prefix>]    timed benches against their budgets, the
                                  delta to the last run
  test run|shot|destroy           the vm test, a screenshot of it, its removal

  --no-system on sync, apply, set: only the user part, as DOT_SYSTEM=skip;
              set still stores a root-owned file through root
  sync --system: enter root even when nothing shows the system layer has work
  dot <command> --help for its flags

  exit: 0 done; 1 failed, for status a check that failed or is pending;
        2 misuse, or an install given up; 3 done with work pending (a system
        part skipped, a module waiting on its packages); 130 interrupted"

# a mistyped command is offered the one within this many edits
const USAGE_COLUMNS_MAX = 80
const COMMAND_TYPO_MAX = 2
# --wrapped: they take any words
const COMMANDS_OPEN = [internal]
# what pipeline-cli.nu runs
const COMMANDS_PIPELINE = [apply plan set status]
const PACKAGE_NAME = '^[A-Za-z0-9@_+][A-Za-z0-9@._+-]*$'

# plan, apply, status and set run in pipeline-cli.nu; dot.nu sends them there itself, this is for a caller of dot-cli.nu
def pipeline-cli []: nothing -> nothing {
    let command = argv-words | get --optional 0
    assert ($command in $COMMANDS_PIPELINE) $"pipeline-cli: ($command) is none of ($COMMANDS_PIPELINE | str join ' ')"
    assert ($PIPELINE_CLI | path exists) $"pipeline-cli: no ($PIPELINE_CLI)"
    exec $nu.current-exe --no-config-file $PIPELINE_CLI ...(argv-words)
}

# this machine as code; `dot sync` brings it to what the repo prescribes
def --wrapped main [...args]: nothing -> nothing {
    let word = $args | get --optional 0

    if $word == null or $word in [--help -h help] {
        let told = $USAGE | split row --regex '[^a-z]+'
        let untold = command-table | get name | each { split row " " | first } | uniq | where $it not-in ($told ++ $COMMANDS_OPEN)
        assert ($untold | is-empty) $"main: the usage leaves out ($untold | str join ' ')"
        assert ($USAGE | lines | all { ($in | str length) <= $USAGE_COLUMNS_MAX }) $"main: the usage wraps on a ($USAGE_COLUMNS_MAX) column console"
        assert ($USAGE | str contains $"($EXIT_ABORTED) misuse, or an install given up") $"main: the usage names another code than ($EXIT_ABORTED)"
        assert ($USAGE | str contains $"($EXIT_PENDING) done with work pending") $"main: the usage names another code than ($EXIT_PENDING)"
        print $USAGE
        return
    }

    let commands = command-table | get name | each { split row " " | first } | uniq
    assert ($word not-in $commands) $"main: ($word) is a command, its own def takes it"
    let near = $commands | where {|name| ($name | str distance $word) <= $COMMAND_TYPO_MAX } | get --optional 0

    die --misuse $"unknown command '($word)'(if $near == null { '' } else { $', maybe ($near)' }); dot lists them"
}

# what an apply would do, touching nothing
def "main plan" [
    ...mods: string@module-ids
    --system   # the system layer
    --force    # as an apply --force would
    --order    # each enabled module with its level and what it waits for
    --modules  # every module: kind, verbs, whether this machine runs it
    --json     # --order or --modules as json
]: nothing -> any {
    pipeline-cli
}

# converge now, no git: system layer from the root-owned copy, then user layer; modules: only their user layer
def "main apply" [
    ...mods: string@module-ids
    --user       # the user layer alone
    --system     # the system layer alone
    --packages   # declared packages, flatpak and nix, then the apply; undeclared ones go after a yes
    --force      # overwrite drift, the live copy preserved aside
    --yes        # with --packages: remove undeclared packages unasked; hand-installed flatpak and nix still ask
    --no-system  # only the user part, same as DOT_SYSTEM=skip
]: nothing -> nothing {
    pipeline-cli
}

# one module by hand: adopt, reset, unlink, remove, restore
def "main module" []: nothing -> nothing { print (command-help module) }

# reverse a native module's last apply; files changed since stay, originals come back
def "main module unlink" [mod: string@module-ids]: nothing -> nothing {
    modules-known $REPO [$mod]
    user-locked
    theme-locked
    guarded unlink {
        let results = unlink-run $mod
        assert equal $results.id [$mod] $"unlink: asked for ($mod), the run reports ($results.id | str join ' ')"
        finish $results
    }
}

# unlink a module and turn it off for this login; --machine: off for the machine too, its packages offered for removal
def "main module remove" [
    mod: string@module-ids
    --machine  # off for the machine too, its packages offered for removal
    --yes      # remove those packages unasked
]: nothing -> nothing {
    modules-known $REPO [$mod]
    user-locked
    theme-locked

    guarded remove {
        let ctx = pipeline-load $REPO user
        let m = module-get $ctx $mod
        assert equal $m.id $mod $"remove: asked for ($mod), found ($m.id)"
        assert ("enable" in $m.cfg) $"remove: ($mod) has no enable option to turn off"
        let dependents = $ctx.modules | where {|d| $d.cfg.enable and $mod in $d.meta.deps } | get id

        if ($dependents | is-not-empty) { error make {msg: $"($dependents | str join ', ') depend on ($mod), remove those first"} }

        if ($m.native | is-not-empty) {
            let unlinked = unlink-run $mod
            assert equal $unlinked.id [$mod] $"remove: asked for ($mod), the unlink reports ($unlinked.id | str join ' ')"
            if not (failures-publish $unlinked) or not ($unlinked | all { $in.ok }) {
                error make {msg: $"($mod): the unlink failed, the module stays on and its packages stay; dot log says why"}
            }
        }

        # a root-owned options file is stored through root, which already ran the module's system part
        let stored = option-write $mod enable false $machine
        if $machine and "system" in $m.verbs and (admin) and not $stored.system_done { system-part $"($mod).enable" }
        let declared = modules-packages ($ctx.modules | where id != $mod) $ctx.platform
        assert ($declared.pacman | is-not-empty) "remove: the other modules declare no package, every one of this machine's would be offered"

        if ($declared.incomplete | is-not-empty) {
            error make {msg: $"not offering packages for removal, these modules declare none right now: ($declared.incomplete | str join ' ')"}
        }

        # installed packages on both sides, so a declared group counts as its members
        let others = packages-resolve $declared.pacman
        # an empty answer from pacman would count what the other modules need as this one's alone
        assert ($others | is-not-empty) "remove: none of the other modules' packages is installed"
        # its packages hook too, WSL's native rule applied, under the system layer where profile-owner reads the owners file
        let mine = with-env {DOT_LAYER: system} { modules-packages-each [$m] $ctx.platform } | first
        assert equal $mine.id $mod $"remove: the packages of ($mine.id) read for ($mod)"

        if not $mine.ok { error make {msg: $"not offering packages for removal, ($mod)'s packages hook failed"} }
        let own = packages-resolve $mine.pacman
        # the same spares as the ledger's removal: dot itself, the shell and the boot chain never go
        let only = $own | where {|p| $p not-in ($others ++ $ctx.platform.packages_keep) and not ($p =~ $PACKAGES_DENY) }

        let denied = $only | where $it =~ $PACKAGES_DENY
        let unnamed = $only | where $it !~ $PACKAGE_NAME
        assert ($denied | is-empty) $"remove: ($denied | str join ' ') would leave no shell, boot chain or dot"
        # they go to root's pacman as arguments
        assert ($unnamed | is-empty) $"remove: ($unnamed | to nuon) are no package names"

        if not $machine and ($only | is-not-empty) {
            print $"($mod) stays on for the system layer, its packages too; --machine turns it off machine-wide and offers them for removal"
        } else if ($only | is-not-empty) {
            print $"packages only ($mod) declares: ($only | str join ' ')"

            let runner = if (system-allowed) { root-runner } else { null }
            assert ($runner in [null pkexec sudo]) $"remove: ($runner) is no way to root"

            if $runner == null {
                print $"remove them as root: pacman -Rns ($only | str join ' ')"
                if (system-allowed) {
                    system-skipped $"packages of ($mod)" false --why "no terminal or graphical session to ask for root from"
                } else if (admin) {
                    system-skipped $"packages of ($mod)" false
                }
            } else if $yes or (tty-confirm "remove them?") {
                # what other modules declare stays out of -s, even when it was first pulled in as a dependency
                if ($others | is-not-empty) { ^$runner pacman -D --asexplicit ...$others out> /dev/null }
                ^$runner pacman -Rns ...$only
                let gone = $others | where $it not-in (packages-resolve $declared.pacman)
                assert ($gone | is-empty) $"remove: ($gone | str join ' ') went too, and other modules declare them"
            }
        }

        pending-exit
    }
}

# carry a live edit of a managed copy back into the module's source, so the next apply keeps it
def "main module adopt" [file: path]: nothing -> nothing {
    user-locked

    guarded adopt {
        let target = $file | path expand --no-symlink
        let ctx = pipeline-load $REPO user
        let planned = pipeline-plan $ctx link [] true
        let matches = $planned | get actions | flatten | where target == $target and decl.kind == file
        let found = $matches | where {|a| $a.kind not-in [remove forget] and not ($a.reason | str starts-with "no longer declared") }
            | get --optional 0

        let copying = $matches | where kind not-in [remove forget] | get module | uniq
        assert (($copying | length) <= 1) $"adopt: ($copying | str join ' and ') both copy ($target)"
        if $found == null and ($matches | is-not-empty) {
            error make {msg: $"($target) is no longer declared by ($matches.0.module), there is nothing to adopt it into; delete or keep it by hand"}
        }

        if $found == null { error make {msg: $"($target) is no file a module copies; dot status lists the changed ones"} }
        if $found.decl.source == null { error make {msg: $"($target) is rendered by ($found.module), adopt it by editing its template"} }
        let source = $found.decl.source
        let checkout = $REPO | path expand
        assert ($source | path expand | str starts-with $"($checkout)/") $"adopt: ($source) lies outside this checkout"
        assert ($source | path exists) $"adopt: ($found.module) copies ($source), which is not there"
        assert ($source != $target) $"adopt: ($target) is its own source"
        if ($source | str starts-with $"($checkout)/configs/secrets/") and not (secret-is-plaintext $source) {
            error make {msg: $"($source) is locked, the edit would be stored in clear: dot secrets unlock, then adopt again"}
        }
        ^cp $target $source
        assert equal (open --raw $source | hash sha256) (open --raw $target | hash sha256) $"adopt: ($source) does not hold the edit"
        log-info $"($target) -> ($source | path relative-to $REPO)"
    }
}

# put one changed managed file back to its module's copy, the edit preserved aside; the module's other files stay
def "main module reset" [file: path]: nothing -> nothing {
    user-locked

    guarded reset {
        let target = $file | path expand --no-symlink
        let ctx = pipeline-load $REPO user
        let planned = pipeline-plan $ctx link [] false
        let row = $planned | where {|m| $m.actions | any {|a| $a.target == $target and $a.decl.kind? == file } } | get --optional 0
        let current = if $row == null { null } else { $row.actions | where target == $target | first }

        if $current == null or $current.kind != drift {
            let managed = $planned | any {|m| $m.prev | any {|o| $o.target? == $target and $o.kind? == file } }
            if $row == null and not $managed { error make {msg: $"($target) is no file a module manages; dot status lists the changed ones"} }
            error make {msg: $"($target) is not changed since its apply, nothing to reset"}
        }

        # an orphan (a module that stopped declaring the file) has no source to put back
        if ($current.reason | str starts-with "no longer declared") {
            error make {msg: $"($target) is no longer declared by ($row.id), there is nothing to reset it to; delete or keep it by hand"}
        }

        let forced = pipeline-plan $ctx link [$row.id] true | where id == $row.id | first
        if $forced.error != null { error make {msg: $"reset ($target): ($forced.error)"} }
        let reset = $forced.actions | where target == $target | first
        assert ($row.actions | where target == $target | length | $in == 1) $"reset: ($row.id) has more than one action on ($target)"
        if $reset.kind == drift { error make {msg: $"($target) stays drift even when forced: ($reset.reason)"} }
        let actions = $row.actions | each {|a| if $a.target == $target { $reset } else { $a } }
        assert equal ($actions | where target != $target) ($row.actions | where target != $target) $"reset: another file of ($row.id) would change"
        let result = pipeline-apply $ctx [($row | update actions $actions | update after [])] link 1 | first
        assert equal $result.id $row.id $"reset: applied ($result.id) for ($row.id)"

        if not $result.ok { error make {msg: $"reset ($target): ($result.error)"} }
        # a held module (packages missing) is recorded pending, nothing written
        if $result.pending? != null { error make {msg: $"reset ($target): ($row.id) is pending, ($result.pending)"} }
        log-info $"($target) <- ($row.id), the edit kept aside: dot status lists preserved copies"
    }
}

# run one module's restore verb (state its link does not already restore)
def "main module restore" [mod: string@module-ids]: nothing -> nothing {
    modules-known $REPO [$mod]
    user-locked

    guarded restore {
        let ctx = pipeline-load $REPO user
        let m = $ctx.modules | where id == $mod | get --optional 0

        if $m == null or "restore" not-in $m.native { error make {msg: $"($mod) has no restore verb"} }
        let r = with-env (platform-env $ctx.platform) { modules-eval [$m] restore {$m.id: $m.cfg} [] --timeout $VERB_WORK_TIMEOUT } | first
        assert equal $r.id $mod $"restore: asked for ($mod), ($r.id) answered"
        if not $r.ok { error make {msg: $"restore ($mod): ($r.error)"} }
    }
}

# options: all, a module's, one; a value sets it, --default resets it; platform[.<key>] the machine's platform keys
def "main set" [
    target?: string@option-keys
    ...value: any@option-values  # read as the option's type (a string as typed, -1 a number), else nuon or json; validated, stored, applied
    --default    # reset it, the layer below applies
    --machine    # the platform's value, for a machine option
    --json       # with schema and live state, for the settings window
    --no-system  # only the user part, same as DOT_SYSTEM=skip; a root-owned file is still stored through root
]: nothing -> any {
    pipeline-cli
}

# a theme by name, or a wallpaper by file name or path under the palette derived from it; a bare name is a theme first
def "main theme" [
    name?: string@theme-names  # none: pick a wallpaper in fzf; random: any wallpaper
    --sync  # with a name or random: wait for every theme verb
]: nothing -> nothing {
    guarded theme {
        match $name {
            null => (wallpaper-pick)
            "random" => (wallpaper-random --sync=$sync)
            _ => (theme-set $name --sync=$sync)
        }
    }
}

# the one command: pull, migrate, install, apply, back up app state, commit the signed generation, push
def "main sync" [
    --no-push    # stop after the apply: no backup, commit or push; a machine that does not sign always stops there
    --yes        # remove undeclared packages without asking; flatpak and nix installed by hand only apply --packages offers
    --no-system  # only the user part, same as DOT_SYSTEM=skip
    --system     # enter root even when nothing shows the system layer has work
    --no-verify  # commit without the formatter, linter and gitleaks gates
]: nothing -> nothing {
    if $no_system and $system { die --misuse "dot sync: --system and --no-system contradict" }
    if $no_system { $env.DOT_SYSTEM = "skip" }
    user-locked
    let flags = (flag no-push $no_push) ++ (flag yes $yes) ++ (flag no-system $no_system) ++ (flag system $system) ++ (flag no-verify $no_verify)
    assert ($flags | all { $in =~ '^--[a-z-]+$' }) $"sync: the re-exec would get ($flags | to nuon) as flags"
    assert ($flags | length | $in <= 4) $"sync: ($flags | str join ' ') hold both --system and --no-system"
    log-tee sync [$nu.current-exe --no-config-file ($REPO | path join scripts dot.nu) sync ...$flags]

    guarded sync {
    # the root copy has none, and nothing there may ever be committed
    assert ($REPO | path join .git | path exists) $"sync: ($REPO) is no git checkout"
        # this process parsed the engine before the pull: a pulled generation runs its install and apply from its own
        # code, in a re-exec that skips the pull
        if ($env.DOT_SYNC_PULLED? | is-empty) {
            let before = ^git -C $REPO rev-parse HEAD | str trim
            assert ($before =~ '^[0-9a-f]{40}$') $"sync: HEAD is ($before), a pull could not be told from none"
            sync-pull $REPO

            if (^git -C $REPO rev-parse HEAD | str trim) != $before {
                log-note "sync: pulled a new generation, going on in its code"
                run-journal
                $env.DOT_SYNC_PULLED = "1"
                exec $nu.current-exe --no-config-file ($REPO | path join scripts dot.nu) sync ...$flags
            }
        }

        let run = update-run $yes $system
        assert equal ($run.install | describe) int $"sync: the install's exit code is ($run.install | to nuon)"
        assert ($run.results | is-not-empty) "sync: a full run planned no module, the generation would vouch for nothing"
        pending-banner-clear
        let clean = failures-publish $run.results
        if $clean { config-banner-clear }

        if not $no_push {
            if (sync-can-sign $REPO) {
                sync-commit $REPO --no-verify=$no_verify
            } else {
                log-note "this machine does not sign: applied, no backup, commit or push"
            }
        }

        run-journal
        if not $clean or $run.install != 0 { exit 1 }
        # pending-exit leaves from inside the guarded body
        crash-retire sync
        pending-exit
    }
}

# generation, pending work, every health check; --brief the failures and pending work alone
def "main status" [
    --brief  # only the failed and pending checks as "<check>: <text>"
    --json   # everything as one record, managed drift and checks included
]: nothing -> nothing {
    pipeline-cli
}

# a run's records (default the last that could change something, status and plan skipped) by module and level;
# --trace the span tree with timings
def "main log" [
    run?: string@run-ids
    --module: string@module-ids      # only this module's records
    --level: string@$LOG_LEVELS = "INFO"  # the lowest level shown
    --trace                          # the span tree with timings and each span's errors
]: nothing -> any {
    let level = $level | str uppercase
    if $level not-in $LOG_LEVELS { die --misuse $"dot log: no level ($level), one of ($LOG_LEVELS | str join ' ')" }
    if $module != null { modules-known $REPO [$module] }
    let file = if $run == null { run-last-changed } else { runs-dir | path join $"($run).jsonl" }

    if $file == null {
        log-note $"no run recorded yet in (runs-dir)"
        return
    }

    if not ($file | path exists) {
        let newest = ls (runs-dir) | where name ends-with ".jsonl" | sort-by name | last 3 | get name | path parse | get stem
        die $"dot log: no run ($run) in (runs-dir); the newest: ($newest | str join ' ')"
    }

    let own = run-records $file

    # root's side of the run: its entries' own files, world-readable, named by the records system-run left
    let roots = $own | where kind? == system-run | get target | where $it =~ $RUN_ID | uniq
        | each { $SYSTEM_STATE | path join runs $"($in).jsonl" } | where ($it | path exists)

    let records = if ($roots | is-empty) { $own } else { $own ++ ($roots | each { run-records $in } | flatten) | sort-by time }

    if $trace {
        let spans = $records | where kind? == span
        let ends = $spans | where phase == end | reduce --fold {} {|e, acc| $acc | upsert $e.span $e }
        let parents = $spans | where phase == begin | reduce --fold {} {|b, acc| $acc | upsert $b.span $b.parent }
        # each span's errors under it: the failed step's cause, the FAILURES line, a crash's
        let errors = $records | where level in [ERROR PANIC] and kind? != span | group-by span

        return ($spans | where phase == begin | each {|b|
            mut depth = 0
            mut up = $b.parent

            # a run file cut short can name a parent it never opened, never more levels than spans
            while ($up | is-not-empty) and $depth < ($spans | length) { $depth += 1; $up = $parents | get --optional $up | default "" }
            let end = $ends | get --optional $b.span
            let indent = '' | fill --width ($depth * 2)

            let failed = $errors | get --optional $b.span | default [] | each {|r|
                $"($indent)  ! ($r.msg)(if ($r.outcome? | is-empty) or $r.outcome == $r.msg { '' } else { $': ($r.outcome)' })"
            }

            [$"($indent)($b.target) ($end.ms? | default '?')ms ($end.outcome? | default 'open')"] ++ $failed
        } | flatten | append ($errors | reject --optional ...($spans | get span | uniq) | values | flatten | each { $"! ($in.msg)" }) | str join "\n")
    }

    let shown = $LOG_LEVELS | skip until { $in == $level }
    assert ("PANIC" in $shown) $"log: at ($level) a crash would not show"

    let rows = $records | where {|r| $r.level in $shown and ($module == null or $r.module == $module) }
    if ($rows | is-empty) { log-note $"no records at ($level) or above(if $module == null { '' } else { $' for ($module)' })"; return }
    # the run is chosen already, so the clock time is all a row needs of its timestamp
    $rows | select time level module msg | update time { into datetime | format date "%H:%M:%S" } | rows-out
}

# which module and run wrote a path, or which module declares a package
def "main explain" [thing: string]: nothing -> nothing {
    guarded explain --read-only {
        let target = if ($thing | str contains "/") { $thing | path expand --no-symlink } else { $thing }
        let is_path = $thing | str contains "/"

        # both layers' records: root's are world-readable, a file the system layer writes has its writer there
        let owners = [(state-dir) $SYSTEM_STATE] | uniq | each { module-records $in } | flatten | each {|r|
            # a barrier's record carries no outputs
            $r.record.outputs? | default [] | where target == $target
                | each { {module: $r.id, verb: $r.verb, output: $in, run: $r.record.run?, time: $r.record.time?} }
        } | flatten

        # meta and packages hooks alike (under the system layer, as doctor reads them), plus the platform's extras
        let declares = if $is_path { [] } else {
            let ctx = pipeline-load $REPO user
            let each = with-env {DOT_LAYER: system} { modules-packages-each $ctx.modules $ctx.platform }
            assert equal ($each | length) ($ctx.modules | length) "explain: a module's packages went unread, the answer could be a false no"
            let mods = $each | where {|p| $thing in ($p.pacman ++ $p.nix ++ ($p.flatpak | columns)) } | get id
            $mods ++ (if $thing in ($ctx.platform.extra_packages? | default []) { ["the platform's extra_packages"] } else { [] })
        }

        # meta.writes: what a step or exec writes in place, so no record holds it (a file, or a dir and all under it);
        # a ~ path is the login's
        let writers = if not $is_path { [] } else {
            modules-discover $REPO [] | where {|m|
                $m.meta.writes? | default [] | path expand --no-symlink
                | any {|w| $target == $w or ($target | str starts-with $"($w)/") }
            } | get id
        }

        assert (($declares | is-empty) or ($writers | is-empty)) $"explain: ($thing) counts as a package and as a path"
        if ($owners | is-empty) and ($declares | is-empty) and ($writers | is-empty) {
            error make {msg: $"no module wrote or declares ($thing)"}
        }

        $owners | each {|o|
            print $"($o.module) ($o.verb): ($o.output.kind) ($o.output.target)"
            if $o.output.source? != null { print $"  from ($o.output.source | str replace $"($REPO)/" '')" }
            print $"  run ($o.run), (try { $o.time | into datetime | format date '%F %H:%M' } catch { $o.time })"
        } | ignore

        $declares | each { print $"($in) declares the package ($thing)" } | ignore
        $writers | each { print $"($in) writes ($thing) from a step \(meta.writes\), unrecorded: no drift check" } | ignore
    }
}

def gate-report [what: string, findings: list<string>, notes: list<string>]: nothing -> nothing {
    assert ($what | is-not-empty) "gate-report: no gate named"
    assert ($findings | all { str trim | is-not-empty }) $"gate-report: ($what) failed on a blank finding"
    assert ($notes | all { str trim | is-not-empty }) $"gate-report: ($what) left a blank note"
    $notes | each { print $"dot test: ($in)" } | ignore

    if ($findings | is-not-empty) {
        print ($findings | str join "\n")
        exit 1
    }

    print $"dot test: ($what) clean"
}

# the static gates (lint, check, fmt), the benches (bench) and the vm test (run, shot, destroy)
def "main test" []: nothing -> nothing { print (command-help test) }

# static checks: module refs, layer rules, ~/sync writes, generated files, *.test.nu
def "main test lint" []: nothing -> nothing {
    let lint = gate-lint
    gate-report lint $lint.findings $lint.notes
}

# every formatter and linter, verified (the sync gate), plus palette.nu against Palette.js
def "main test check" []: nothing -> nothing {
    let gates = [{|| gate-tools false } {|| gate-palette }] | par-each --keep-order {|gate| do $gate }
    assert equal ($gates | length) 2 "test check: a gate gave no answer"
    gate-report check ($gates.findings | flatten) ($gates.notes | flatten)
}

# every formatter applied, then what is left
def "main test fmt" []: nothing -> nothing {
    let tools = gate-tools true
    $tools.notes | each { print $"dot test: ($in)" } | ignore
    if ($tools.findings | is-empty) { print "dot test: formatted, no findings"; return }
    print ($tools.findings | str join "\n")
    print $"dot test: formatted; ($tools.findings | length) finding\(s\) remain \(run after installing any missing tool\)"
}

# warm runs of each bench against its budget (scripts/lib/bench.nu); exit 1 when a p95 misses it
def "main test bench" [
    --only: string  # the benches whose name starts with this, in any group
    --runs: int     # timed runs per bench in place of each one's own count
    --slow          # the slow group (dot test lint) instead of the default one
]: nothing -> nothing {
    if $runs != null and $runs < 1 { die --misuse "--runs takes 1 or more" }
    if not (bench-run $only $runs $slow) { exit 1 }
}

const VM_NAME = "archlinux-test"

# end-to-end vm test from the lsck0 iso, hours a run; logs in $XDG_CACHE_HOME/vm-test/<name>/logs/<scenario>
def "main test run" [
    --iso: path          # the iso to boot; none: the latest lsck0 release, verified
    --platform: string   # the guest's platform over the scenario's
    --user: string       # the guest's login; none: luca
    --profile: string    # the guest's profile over the scenario's
    --master             # github master instead of a snapshot of the working tree
    --name: string = $VM_NAME  # the vm's name
    --scenario: string@vm-scenario-names = "home"  # comma list of scenarios and presets (scripts/lib/vm/scenarios.nuon), or all
    --dry-run  # print each run's answers, network and snapshot edits, boot nothing
]: nothing -> nothing {
    assert ($VM_NAME =~ '^[a-z0-9-]+$') $"test run: ($VM_NAME) names a libvirt domain and a dir"
    guarded test {
        if not $dry_run {
            let problems = gate-lint | get findings
            if ($problems | is-not-empty) { error make {msg: ($problems | str join "\n")} }
        }

        assert ($USER =~ '^[a-z_][a-z0-9_-]*$') $"test run: the guest's login ($USER) is none useradd takes"
        assert ("home" in (vm-scenario-names)) "test run: the default scenario is not in scenarios.nuon"
        vm-test $name $iso $scenario $platform $profile ($user | default $USER) $master $dry_run
    }
}

# screenshot of the test vm to $XDG_CACHE_HOME/vm-test/<name>/screen.png
def "main test shot" [--name: string = $VM_NAME]: nothing -> nothing {
    guarded test {
        let shot = screenshot $name
        assert ($shot | path exists) $"test shot: no ($shot), yet nothing failed"
        print $shot
    }
}

# delete the test vm and its disk
def "main test destroy" [--name: string = $VM_NAME]: nothing -> nothing { guarded test { vm-destroy $name } }

# the git-crypt worktree behind the yubikey
def "main secrets" []: nothing -> nothing { print (command-help secrets) }
# enroll a yubikey for secrets (every step, or the named ones)
def "main secrets init" [...steps: string]: nothing -> nothing { guarded secrets { yubikey-init ...$steps } }
# re-seal the git-crypt key to every enrolled key's recipient
def "main secrets seal" []: nothing -> nothing { guarded secrets { yubikey-seal } }
# pull and unlock configs/secrets/ with a touch of the yubikey, or --identity <age file> without one
def "main secrets unlock" [--identity: path]: nothing -> nothing { guarded secrets { yubikey-unlock --identity=$identity } }
# lock configs/secrets/ again
def "main secrets lock" []: nothing -> nothing { guarded secrets { yubikey-lock } }
# what is due for rotation or a recovery drill
def "main secrets audit" [
    --brief  # only what is due, as "fail|note <text>"
]: nothing -> nothing { guarded audit --read-only { audit-run --brief=$brief } }
# record <paths> as rotated today
def "main secrets audit rotated" [...paths: path]: nothing -> nothing { guarded audit { audit-rotated ...$paths } }
# record the recovery drill as done today
def "main secrets audit drilled" []: nothing -> nothing { guarded audit { audit-drilled } }

# plumbing for scripts, units and completion; dot internal --help
def --wrapped "main internal" [...args]: nothing -> nothing {
    assert ($INTERNAL | path exists) $"internal: no ($INTERNAL)"
    if ($args | get --optional 0) in [complete completions] {
        $env.DOT_COMMANDS = command-table | to nuon
    }
    exec $nu.current-exe --no-config-file $INTERNAL ...$args
}

# answers a mistyped word in dot's own form before nushell's parser answers it with its own frame
let words = argv-words
if ($words | is-not-empty) and $words.0 not-in $COMMANDS_OPEN {
    let table = command-table
    let undescribed = $table | where description == "" | get name
    assert ($undescribed | is-empty) $"dot: ($undescribed | str join ' ') say not what they do, the help would list them blank"
    let unknown = $COMMANDS_OPEN ++ $COMMANDS_PIPELINE | where $it not-in $table.name
    assert ($unknown | is-empty) $"dot: ($unknown | str join ' ') are no commands of this file"
    let misuse = words-misuse $table $words $COMMANDS_OPEN

    if $misuse != null { die --misuse $misuse }
    let help = words-help $table $words $COMMANDS_OPEN

    if $help != null {
        print $help
        exit 0
    }
}
