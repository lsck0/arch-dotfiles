# The runs behind dot's commands, the system layer through root included.

const REPO = path self ../..
use log.nu *
use cli.nu [flag jobs root-runner theme-lock-during]
export use reexec.nu [user-locked]
use state.nu [
    dir-create SYSTEM_REPO SYSTEM_STATE LIB_DIR state-dir module-records save-atomic EXIT_ABORTED EXIT_PENDING xdg CONFIG_ISSUE
    PENDING_ISSUE file-trim file-lines admin nu-bin recorded-hashes outputs-hashes
]
use doctor.nu [doctor-checks]
use platform.nu [platform-load PLATFORM_NAME_FILE]
use profile.nu [profile-has]
use modules.nu [modules-packages modules-packages-each]
use pipeline.nu [
    module-get pipeline-load pipeline-plan pipeline-apply claims-others pending-save pipeline-progress pending-recorded
    pending-network pending-id pending-user-only pending-layer-lines user-installed nix-stale packages-absent THEME_VERB_TIMEOUT
    NIX_FLAGS
]
use converge.nu [state-read observe-outputs plan-module apply-module state-write output-file-state unit-state-holds action-recorded dir-hidden]
use ledger.nu [ledger-units ledger-get ledger-diff ledger-remove packages-convergence mirror-awaits]
use migrate.nu [migrations-fresh migrations-run migrations-pending]
use ../../configs/base/yubikey/scripts/yubikey.nu [yubikey-unlock]
use std/assert
use system.nu [system-pack system-archive system-secrets-digest entry-parses ENTRY SYSTEM_STAGES SYSTEM_SECRETS_DIGEST RUN_ID]
use ../../configs/core/wallust/scripts/wallpaper.nu [wallpaper-set]
use cause.nu [cause-from-error cause-text failure-line failure-is-system names-shown SYSTEM_FIX]
use online.nu [network-offline]
use usage.nu [counted]
use proc.nu [succeeds]
use fetch.nu [GIT_STALL_LIMITS]

export const INTERNAL = path self internal.nu
export const PIPELINE_CLI = path self pipeline-cli.nu
const FAILURES = "FAILURES.config"
const FAILURES_INSTALL = "FAILURES.install"
const FAILURES_PUBLISHED = $REPO | path join $FAILURES
const NIXPKGS = "github:NixOS/nixpkgs/2786a2a72088ecf32aea5b3ec52099e6a7cff78f" # committed 2026-11-21
const FLATHUB = "https://dl.flathub.org/repo/flathub.flatpakrepo"
const LFS_FILTER = [
    -c "filter.lfs.clean=git-lfs clean -- %f" -c "filter.lfs.smudge=git-lfs smudge -- %f"
    -c "filter.lfs.process=git-lfs filter-process" -c filter.lfs.required=true
]
# the whole lfs pull's bound (all ~300 MB at 1 Mbit/s); GIT_STALL_LIMITS end a stall sooner; GNU timeout's units
const LFS_PULL_TIMEOUT = "1h"
const LFS_PULL_KILL_AFTER = "10s"
const EXIT_TIMED_OUT = 124
# a pull that failed (a stall, a link drop) before its bound gets these waits, then one more try each
const LFS_PULL_WAITS = [10sec 30sec]
# nix has hung idle mid-substitution, no connection open, past its own stalled-download-timeout; the paths fetched
# before the kill stay in the store, so the next pass resumes
const NIX_PROFILE_TIMEOUT = "1h"
const NIX_PROFILE_KILL_AFTER = "30s"
const FLATPAK_SYSTEM_EXPORTS = "/var/lib/flatpak/exports/share"
const FLATPAK_USER_EXPORTS = ".local/share/flatpak/exports/share"
const DATA_DIRS_DEFAULT = "/usr/local/share:/usr/share"
# the first root copy, before root has an entry of its own: system-unpack from this checkout, under root's lock
const SYSTEM_SEED = (
    'set -e; umask 022; mkdir -p "${1%/*}"; exec flock "${1%/*}/lock" /usr/bin/nu --no-config-file --stdin -I "$2" -c '
    + '"use system.nu [system-unpack]; \$in | into binary | system-unpack \"$1\" \"$3\""'
)
# bash, $0 the log, "$@" the command; no pty of its own, so sudo still finds its ticket in the caller's session
const LOG_TEE = (
    'printf "%s: %s\n" "$(date --iso-8601=seconds)" "$*" > "$0"; '
    + '"$@" 2>&1 | tee --append --ignore-interrupts -- "$0"; exit "${PIPESTATUS[0]}"'
)
# the actions undoing an output no longer declared; disable counts too unless its decl declares the unit disabled
const UNDO_KINDS = [remove unmask unmerge undo forget]
# doctor checks that must report ok for a sync to leave root out; failures is absent, failures-system picks root's lines
const IDLE_CHECKS = [config pending snapshot packages]
# what a sync names of one reason to enter root before it counts the rest
const DUE_SHOWN = 5
# sudo's pty can take the interrupt alone; the exit code (130, or -2) carries it
const EXIT_INTERRUPTED = [130 -2]
# pkexec's own codes: the prompt was dismissed, the caller is not authorized
const PKEXEC_DECLINED = [126 127]
const CHECKUPDATES_TIMEOUT_S = 30
# checkupdates' exit code with nothing to upgrade
const CHECKUPDATES_NONE = 2
# what the palette is made from; a mod.nu edit re-runs only that module's theme verb, not every module's
const THEME_STAMP_PATHS = [configs/core/wallust themes]
# a fresh install's theme: its wallpaper makes wallpaper.nu apply its palette
const THEME_DEFAULT = path self ../../themes/kanagawa.json
# in the user's state: id -> {input: what this user's system plan saw, root: root's converged record of it then}
const SYSTEM_INPUTS = "system-inputs.nuon"
# the slowest modules a run's summary names
const SLOWEST_SHOWN = 5
const COMMIT_SHA = '^[0-9a-f]{40}$'
const INPUT_HASH = '^[0-9a-f]{64}$'
# what system-apply.nu's `apply` takes, and the steps it reports
const ENTRY_STAGES = [install config sync]
const REPORT_STAGES = [install packages config]
const PLAN_VERBS = [link theme system unlink]
const CONFLICT_MARKER = '^(<{7}|>{7}) '

def summary [results: table]: nothing -> nothing {
    let negative = $results | where {|r| $r.ms < 0 } | get --optional id
    assert ($negative | is-empty) $"summary: a module that took less than no time: ($negative | str join ' ')"
    let outcomes = $results | get outcomes | flatten
    let counts = $outcomes | group-by kind | items {|k, v| $"($v | length) ($k)" } | str join ", "
    let busy = $results | where {|r| ($r.outcomes | is-not-empty) or ($r.log | str trim | is-not-empty) } | get id | uniq
    let waiting = $results | where pending? != null | get id | uniq
    let total = $results.id | uniq | length
    let skipped = $total - ($busy ++ $waiting | uniq | length)
    assert ($skipped >= 0) $"summary: ($busy | length) busy and ($waiting | length) waiting of ($total) modules"
    let held = if ($waiting | is-empty) { "" } else { $", ($waiting | length) pending" }

    log-info $"(counted $total module), ($skipped) unchanged($held)(if ($counts | is-empty) { '' } else { $', ($counts)' })" {kind: summary}
    let slow = $results | sort-by ms --reverse | first $SLOWEST_SHOWN
        | each { $"($in.ms / 1000 | math round --precision 1)s ($in.id)" } | str join ", "

    log-debug $"slowest: ($slow)"
}

export def plan-print [planned: table, verb: string, modules: table = [], mods: list<string> = []]: nothing -> nothing {
    assert ($verb in $PLAN_VERBS) $"plan-print: no plan of ($verb)"
    let ids = ($planned | get --optional id) ++ ($modules | get --optional id)
    let unknown = $mods | where $it not-in $ids
    assert ($unknown | is-empty) $"plan-print: neither planned nor a module: ($unknown | str join ' ')"
    let silent = $planned | where {|m| $m.pending? == "" or $m.error == "" } | get --optional id
    assert ($silent | is-empty) $"plan-print: held or failed without a word: ($silent | str join ' ')"
    let busy = $planned | where {|m| $m.pending? != null or $m.error != null or ($m.actions | any { $in.kind != skip }) }

    for m in $busy {
        if $m.pending? != null {
            print $"($m.id): pending, ($m.pending)(if $m.error == null { '' } else { $'; error: ($m.error)' })"
        } else if $m.error != null {
            print $"($m.id): error: ($m.error)"
        } else {
            print ($m.label? | default $m.id)
            $m.actions | where kind != skip | each {|a|
                print $"  ($a.kind | fill --width 8) ($a.target)(if ($a.reason | is-empty) { '' } else { $'  (($a.reason))' })"
            } | ignore
        }
    }

    let layer = if $verb == "system" { "system" } else { "user" }

    let absent = $mods | where $it not-in $planned.id | each {|id|
        let m = $modules | where id == $id | first
        if not $m.cfg.enable { $"($id): disabled on this machine" } else { $"($id): no ($layer) layer" }
    }

    $absent | each { print $in } | ignore
    if ($busy | is-empty) and ($absent | is-empty) { print (if $verb == "unlink" { "nothing to undo" } else { "nothing to apply" }) }
}

# The checkout's files still holding a merge's conflict markers, which an apply would install as they are.
export def conflicts-marked [repo: path]: nothing -> list<string> {
    assert ($repo | str starts-with "/") $"conflicts-marked: ($repo) depends on the working directory"
    let unmerged = ^git -C $repo ls-files --unmerged -z | complete | get stdout | split row (char nul) | where $it != ""
        | each { split row (char tab) | skip 1 | str join (char tab) } | uniq
    assert ("" not-in $unmerged) "conflicts-marked: git lists an unmerged file without its name"
    $unmerged | where {|file| succeeds grep --quiet --extended-regexp $CONFLICT_MARKER ($repo | path join $file) }
}

def conflicts-refuse []: nothing -> nothing {
    let marked = conflicts-marked $REPO
    if ($marked | is-not-empty) {
        error make {msg: $"nothing applied: ($marked | str join ', ') in ($REPO) still hold a sync's conflict markers, resolve them first"}
    }
}

# The user layer's run; --user-only notes the system parts left out, --ctx reuses a user layer the caller loaded.
export def --env link-run [mods: list<string>, force: bool, --user-only, --ctx: record]: nothing -> table {
    let full = $mods | is-empty
    assert (($env.DOT_LAYER? | default user) == user) "link-run: the user layer would be recorded in root's state"
    assert ($ctx == null or $ctx.layer == user) $"link-run: handed the ($ctx.layer?) layer"
    assert ($THEME_DEFAULT | path exists) $"link-run: no ($THEME_DEFAULT) for a first palette"
    let ctx = if $ctx != null { $ctx } else { pipeline-load $REPO user --progress=$full --only=(if $full { null } else { $mods }) }
    assert equal $ctx.repo $REPO "link-run: the modules of another checkout"
    conflicts-refuse
    # an added login or WSL has no install chain to do this: its first sync would take a migration it pulls for one that
    # came before the login
    if (migrations-fresh user) { migrations-run $REPO user --baseline | ignore }
    let planned = pipeline-plan $ctx link $mods $force --progress=$full

    let unasked = $planned | get --optional id | where $it not-in $mods
    assert ($full or ($unasked | is-empty)) $"link-run: ($mods | str join ' ') asked, ($unasked | str join ' ') planned too"

    $env.DOT_FULL_RUN = $full
    failures-open
    let results = pipeline-apply $ctx $planned link (jobs)
    let unplanned = $results | get --optional id | where $it not-in ($planned | get --optional id)
    assert ($unplanned | is-empty) $"link-run: ran what it never planned: ($unplanned | str join ' ')"
    pending-save $planned.id $results --full=$full
    if ($results | any { $in.pending? != null }) { $env.DOT_SYSTEM_PENDING = true }
    let waiting = $results | where pending? != null | get id
    # planned under the lock too: a switch before it changed the wallpaper this reads, one after it themes everything anew
    let themed = theme-lock-during {
        let theme = theme-plan $ctx $planned $mods $waiting
        if ($theme.planned | is-empty) { [] } else {
            pipeline-apply $ctx $theme.planned theme (jobs) [$theme.wallpaper] --timeout $THEME_VERB_TIMEOUT
        }
    }

    if $full {
        for dir in [$nu.home-dir ($nu.home-dir | path join .local bin)] {
            ls -a $dir | where type == symlink
            | where {|l| not ($l.name | path exists) and ((^readlink $l.name) | str starts-with $"($REPO)/") }
            | each { rm $in.name } | ignore
        }

        # a failure here is one more line of this run's failures, never a throw past the summary that publishes them
        let units = try { ledger-units $REPO ($ctx.modules | where cfg.enable) user } catch {|e|
            fail $"ledger: disabling dropped units: (cause-text (cause-from-error $e))"
            {by_hand: []}
        }
        $units.by_hand | each { log-info $"enabled by hand, not managed: ($in)" } | ignore
        # the theme is wallust's: a machine without it (a base install) has no palette and no ~/.cache/wal to theme
        if ($ctx.modules | any {|m| $m.id == "core/wallust" and $m.cfg.enable and not $m.broken }) { theme-init }
    } else if "core/wallust" in $mods {
        # a changed template is rendered by this run, not by the next theme switch
        theme-init
    }

    summary ($results ++ $themed)
    let system_left = $ctx.modules | where {|m| $m.id in $mods and "system" in $m.native } | get id

    if $user_only and ($system_left | is-not-empty) and $env.DOT_SYSTEM? != "skip" {
        log-note $"system part not applied: ($system_left | str join ' '); dot apply --system converges it"
    }

    $results ++ $themed
}

# The modules an apply's theme pass runs: those its link pass planned, plus the named ones (every one on a full run)
# with a theme verb but no link, which the link pass never plans.
export def theme-ids [modules: table, planned: table, mods: list<string>, waiting: list<string>]: nothing -> list<string> {
    let unplanned = $waiting | where $it not-in ($planned | get --optional id)
    assert ($unplanned | is-empty) $"theme-ids: waits without a plan: ($unplanned | str join ' ')"
    # a gone module's revert row has no module left to theme, and pipeline-plan rejects its id
    let live = $modules | where not broken
    let linked = $planned | where native and id in $live.id and id not-in $waiting | get id

    let named = {|m| ($mods | is-empty) or $m.id in $mods }
    let theme_only = $live | where {|m| (do $named $m) and $m.cfg.enable and "theme" in $m.native and "link" not-in $m.native }

    let themed = $linked ++ $theme_only.id | uniq
    let held = $themed | where $it in $waiting
    assert ($held | is-empty) $"theme-ids: themes what its link pass held: ($held | str join ' ')"
    $themed
}

# The theme pass beside a link pass's plan: {wallpaper, planned}, no rows before wallust rendered a wallpaper.
export def theme-plan [ctx: record, planned: table, mods: list<string>, waiting: list<string>]: nothing -> record {
    assert ($ctx.layer == user) $"theme-plan: a palette for the ($ctx.layer) layer"
    let link = xdg cache wal wallpaper
    let ids = theme-ids $ctx.modules $planned $mods $waiting
    # an empty id list means every module to pipeline-plan: a run that planned no link rows themes none
    if not ($link | path exists) or ($ids | is-empty) { return {wallpaper: null, planned: []} }
    let wallpaper = ^readlink -f $link | str trim

    let themes = pipeline-plan $ctx theme $ids false [$wallpaper] --revert-all=($mods | is-empty) | where native
    let unasked = $themes | get --optional id | where $it not-in $ids
    assert (($mods | is-empty) or ($unasked | is-empty)) $"theme-plan: themes more than it was asked: ($unasked | str join ' ')"
    {wallpaper: $wallpaper, planned: $themes}
}

def theme-init []: nothing -> nothing {
    let files = ^git -C $REPO ls-files --cached --others --exclude-standard ...$THEME_STAMP_PATHS | lines | where $it != ""
        | each {|f| $REPO | path join $f } | where ($it | path exists) | uniq

    if ($files | is-empty) {
        # sha1sum without a file reads stdin
        fail (failure-line core/wallust theme/init $"git lists none of ($THEME_STAMP_PATHS | str join ' ')")
        return
    }

    let stamp = ^sha1sum ...$files | ^sha1sum | str trim
    # a stamp of nothing equals the one no render ever wrote
    assert ($stamp != "") "theme-init: sha1sum printed no stamp"
    let cache = xdg cache wal
    let link = $cache | path join wallpaper

    if ($link | path exists) and (file-trim ($cache | path join .theme-stamp)) == $stamp { return }
    let wallpaper = if ($link | path exists) { ^readlink -f $link | str trim } else { open $THEME_DEFAULT | get wallpaper }
    assert ($wallpaper != "") $"theme-init: neither ($link) nor ($THEME_DEFAULT) names a wallpaper"
    # no stamp on a failed render: the next apply renders again
    try {
        wallpaper-set $wallpaper --sync
        $"($stamp)\n" | save --force ($cache | path join .theme-stamp)
    } catch {|e|
        fail (failure-line core/wallust theme/init $"rendering ($wallpaper): (cause-text (cause-from-error $e))")
    }
}

def --env failures-open []: nothing -> nothing {
    if ($env.FAILURES_FILE? | is-empty) {
        # any other name comes back unchanged: the failures would go into the run's own log
        assert ($env.DOT_RUN_FILE? | default "" | str ends-with ".jsonl") $"failures-open: the run file is '($env.DOT_RUN_FILE?)'"
        $env.FAILURES_FILE = $env.DOT_RUN_FILE | str replace ".jsonl" ".failures"
        $env.DOT_FAILURES_OWNED = true
    }
}

# Publishes the run's failures into published (the checkout's FAILURES.config), false when the run failed.
export def failures-publish [results: table, published: path = $FAILURES_PUBLISHED]: nothing -> bool {
    assert ($published | path basename | str starts-with "FAILURES") $"failures-publish: a clean run would delete ($published)"
    let owned = $env.DOT_FAILURES_OWNED? == true
    assert (not $owned or ($env.FAILURES_FILE? | is-not-empty)) "failures-publish: the run's own failures went nowhere"
    assert ($env.FAILURES_FILE? != $published) $"failures-publish: publishes ($published) over itself"
    let full = $env.DOT_FULL_RUN? == true
    let failures = if $owned { file-trim $env.FAILURES_FILE } else { "" }
    # carried through: every result of theirs ok and none pending, so their earlier failures are over
    let cleared = $results | group-by id | items {|id, rows| if ($rows | all {|r| $r.ok and $r.pending? == null }) { $id } } | compact
    assert ($cleared | all { $in !~ '\s' }) $"failures-publish: a line starts with its module's id, one word: ($cleared | to nuon)"
    # a partial run keeps earlier lines but for modules it carried through; a system line ends only when system ran
    let system_ran = $env.DOT_SYSTEM_RAN? == true
    let lines = file-lines $published
    let earlier = $lines | where {|l| ($l | split row " " | first) not-in $cleared or ((failure-is-system $l) and not $system_ran) }

    if ($failures | is-not-empty) {
        let kept = if not $full { $earlier } else if not $system_ran { $earlier | where {|l| failure-is-system $l } } else { [] }
        let failures = $kept | append ($failures | lines) | where ($it | str trim) != "" | uniq | str join "\n"

        $"($failures)\n" | save-atomic $published
        print "=== FAILED ==="
        print $failures
        return false
    }

    if ($results | any { not $in.ok }) { return false }

    if $owned and not $full and ($published | path exists) {
        if ($earlier | is-empty) { rm --force $published } else if ($earlier | length) != ($lines | length) {
            $earlier | to text | save-atomic $published
        }
        return true
    }

    if $owned and $full {
        # a user-only run cannot vouch for the system layer: the user layer passed in full, only its system lines stay
        let system = if $system_ran { [] } else { $lines | where {|l| failure-is-system $l } }
        if ($system | is-empty) { rm --force $published } else { $system | to text | save-atomic $published }
    }

    true
}

export def finish [results: table]: nothing -> nothing {
    let undecided = $results | where {|r| $r.ok? == null } | get --optional id
    assert ($undecided | is-empty) $"finish: neither done nor failed: ($undecided | str join ' ')"
    run-journal
    pending-banner-clear
    if not (failures-publish $results) { exit 1 }
    config-banner-clear
}

# Removes a login banner through root's entry verb; a refusal leaves it up, noted.
def banner-remove [banner: path, verb: string]: nothing -> nothing {
    assert ($banner in [$CONFIG_ISSUE $PENDING_ISSUE]) $"banner-remove: ($banner) is no banner of the chain"
    assert ($verb in [banner-clear banner-pending-clear]) $"banner-remove: ($verb) removes no banner"
    let runner = system-runner
    let r = ^$runner ($SYSTEM_REPO | path join $ENTRY) $verb | complete
    if $r.exit_code != 0 { log-note $"($banner) left in place: ($runner) ($verb) exited ($r.exit_code)" }
}

# A failed config stage's login banner goes once a full apply, both layers run, left no FAILURES.config behind.
export def config-banner-clear []: nothing -> nothing {
    assert ($CONFIG_ISSUE != $PENDING_ISSUE) "config-banner-clear: would take the network-wait banner along"
    if not ($CONFIG_ISSUE | path exists) or $env.DOT_FULL_RUN? != true or $env.DOT_SYSTEM_RAN? != true { return }
    if not ($FAILURES_PUBLISHED | path exists) { banner-remove $CONFIG_ISSUE banner-clear }
}

# The install chain's network-wait banner goes once no module of either layer waits on the network, whatever failed.
export def pending-banner-clear []: nothing -> nothing {
    if not ($PENDING_ISSUE | path exists) or not (system-allowed) { return }
    if (pending-network (pending-recorded) | get offline | is-empty) { banner-remove $PENDING_ISSUE banner-pending-clear }
}

export def system-allowed []: nothing -> bool {
    $env.DOT_SYSTEM? != "skip" and (admin)
}

# The argv that runs argv with its output teed into log, marked so the command does not wrap itself again.
export def log-tee-argv [log: path, argv: list<string>]: nothing -> list<string> {
    assert ($argv | is-not-empty) $"log-tee-argv: nothing to run into ($log)"
    assert ($log | str starts-with "/") $"log-tee-argv: ($log) depends on the working directory"
    [env DOT_PTY_LOG=1 bash -c $LOG_TEE $log ...$argv]
}

# At a terminal, re-execs argv with its output also in <checkout>/<name>.log; colour is forced as it writes to a pipe.
export def --env log-tee [name: string, argv: list<string>]: nothing -> nothing {
    assert ($name =~ '^[a-z-]+$') $"log-tee: '($name)' names no log of the checkout"
    assert ($argv | is-not-empty) $"log-tee ($name): script would open a shell"
    if ($env.DOT_PTY_LOG? | is-not-empty) {
        $env.config.use_ansi_coloring = true
        return
    }

    if (is-terminal --stdout) { exec ...(log-tee-argv ($REPO | path join $"($name).log") $argv) }
}

# At a terminal, re-execs the pipeline CLI with args, its output also in <checkout>/<name>.log; no tty on stdin is unattended.
export def --env log-tee-pipeline [name: string, args: list<string>]: nothing -> nothing {
    assert ($args | is-not-empty) $"log-tee-pipeline ($name): no command for ($PIPELINE_CLI)"
    assert ($PIPELINE_CLI | path exists) $"log-tee-pipeline ($name): no ($PIPELINE_CLI), the run would end in its log"
    if not (is-terminal --stdin) { $env.DOTFILES_UNATTENDED = "1" }
    log-tee $name [$nu.current-exe --no-config-file $PIPELINE_CLI ...$args]
}

# What runs the system layer: the caller's DOTFILES_ROOT_RUNNER, else root-runner's pick, else sudo.
def system-runner []: nothing -> string {
    let runner = $env.DOTFILES_ROOT_RUNNER? | default --empty (root-runner) | default sudo
    assert ($runner !~ '^\s*$') "system-runner: root's entry would run as this user"
    $runner
}

# Root's copy from this checkout, without an entry of root's to unpack it: only sudo at a terminal does that.
def system-seed [runner: string, head: string, why: string]: nothing -> nothing {
    if $runner != "sudo" { error make {msg: $"($SYSTEM_REPO) ($why), run dot apply at a terminal once"} }
    assert ($head =~ $COMMIT_SHA) $"system-seed: '($head)' is no commit"
    assert ($REPO != $SYSTEM_REPO) "system-seed: root's copy cannot seed itself"
    assert ($LIB_DIR | path join system.nu | path exists) $"system-seed: root would load no system.nu from ($LIB_DIR)"
    system-pack $REPO | ^sudo sh -c $SYSTEM_SEED sh $SYSTEM_REPO $LIB_DIR $head
}

# What root left in SYSTEM_STAGES for this run, null when it is another run's or unreadable.
def stages-read [run: string]: nothing -> any {
    assert ($run == "" or $run =~ $RUN_ID) $"stages-read: '($run)' is no run id, no report would match"
    let report = try { open $SYSTEM_STAGES } catch { null }
    if $report != null and $report.run? == $run and $run != "" { $report } else { null }
}

# Enters copy's `apply` for stage, archive on stdin, the run id as its third positional.
export def entry-enter [runner: string, copy: path, head: string, stage: string, run: string, flags: list<string>, archive: binary]: nothing -> int {
    assert ($head =~ $COMMIT_SHA) $"entry-enter: '($head)' is no commit"
    # positional: a stray word here would shift into another parameter of root's
    assert ($run == "" or $run =~ $RUN_ID) $"entry-enter: '($run)' is no run id"
    assert ($flags | all { str starts-with "--" }) $"entry-enter: a positional among ($flags | str join ' ')"
    assert ($copy | str starts-with "/") $"entry-enter: ($copy) depends on root's working directory"
    assert (($archive | bytes length) > 0) "entry-enter: root would unpack nothing over its copy"
    let run_argv = if $run == "" { [] } else { [$run] }
    try { $archive | ^$runner ($copy | path join $ENTRY) apply $head $stage ...$run_argv ...$flags; 0 } catch {|e| $e.exit_code? | default 1 }
}

# One root entry for a stage of system-apply.nu's `apply`: {code, stages: [{stage, code, failures}], run: root's id}.
def system-run [stage: string, --force, --yes]: nothing -> record {
    assert ($stage in $ENTRY_STAGES) $"system-run: root's entry has no stage ($stage)"
    conflicts-refuse
    let runner = system-runner
    if not (root-prompt-accepted $runner) { return {code: 1, stages: [], run: null, declined: true} }
    let head = ^git -C $REPO rev-parse HEAD | str trim
    assert ($head =~ $COMMIT_SHA) $"system-run: root is handed ($head | to nuon) as the commit"
    let entry = $SYSTEM_REPO | path join $ENTRY

    if not ($entry | path exists) { system-seed $runner $head $"has no ($ENTRY) yet" }
    let run = $env.DOT_RUN_ID? | default "" | if $in =~ $RUN_ID { $in } else { "" }
    let flags = [--unattended=($env.DOTFILES_UNATTENDED? == "1")] ++ (flag force $force) ++ (flag yes $yes)
    let archive = system-archive $REPO (platform-load $REPO).facts.wireguard?
    let enter = {|| entry-enter $runner $SYSTEM_REPO $head $stage $run $flags $archive }
    mut code = do $enter

    # an entry that stopped parsing (a nushell upgrade, a broken tree shipped earlier) cannot unpack its own replacement
    if $code != 0 and (stages-read $run) == null and not (entry-parses $SYSTEM_REPO) {
        log-warn $"($entry) does not parse any more, replacing the root copy from this checkout"
        system-seed $runner $head $"holds an ($ENTRY) that does not parse"
        $code = do $enter
    }

    if $code in $EXIT_INTERRUPTED {
        log-err "interrupted (ctrl+c) in the system layer: the run stopped, its later phases did not run"
        exit 130
    }

    let report = stages-read $run
    if $report != null { log-debug $"system ($stage): root's run ($report.root_run)" {kind: system-run, target: $report.root_run} }
    {code: $code, stages: ($report.stages? | default []), run: $report.root_run?}
}

# What a step of a root entry ended with: its own code, the entry's without a report, null when never reached.
export def stage-code [ran: record, stage: string]: nothing -> any {
    assert ($stage in $REPORT_STAGES) $"stage-code: root reports no step ($stage)"
    if ($ran.stages | is-empty) { return $ran.code }
    let rows = $ran.stages | where stage == $stage
    assert (($rows | length) < 2) $"stage-code: ($stage) reported ($rows | length) times"
    $rows | get --optional 0.code
}

export def --env system-skipped [what: string, pending: bool, --why: string = "DOT_SYSTEM=skip"]: nothing -> nothing {
    assert ($why != "") $"system-skipped: no reason for ($what)"
    assert ($what != "") $"system-skipped \(($why)\): which part"
    if $pending { pending-add $what } else { $env.DOT_SYSTEM_PENDING = true }
    log-note $"system part pending \(($why)\): ($what)"
}

# Leaves what to the next dot apply: dot status lists it, a sync enters root for it, this run ends pending (exit 3).
export def --env pending-add [what: string]: nothing -> nothing {
    assert ($what =~ '\S') "pending-add: a blank line would name nothing"
    assert ("\n" not-in $what) $"pending-add: ($what | to nuon) would read back as several parts"
    if $what not-in (pending-read) { $"($what)\n" | save --append (pending-file) }
    $env.DOT_SYSTEM_PENDING = true
}

# Whether root's prompt went through before an entry: sudo --validate asks it alone, so a refused or cancelled one is
# told from a root step that failed; pkexec asks inside the entry, its exit code tells (entry-declined).
export def root-prompt-accepted [runner: string]: nothing -> bool {
    assert ($runner != "") "root-prompt-accepted: no runner"
    $runner != "sudo" or (try { ^sudo --validate; true } catch { false })
}

# Whether a root entry never started: its sudo prompt or pkexec's was dismissed or refused, so root reported nothing.
export def entry-declined [ran: record, runner: string]: nothing -> bool {
    assert ($ran.code? != null) $"entry-declined: an entry without its exit code: ($ran | to nuon)"
    ($ran.declined? | default false) or ($runner == "pkexec" and ($ran.stages | is-empty) and $ran.code in $PKEXEC_DECLINED)
}

# A declined entry left the system layer as it was: pending, not failed, and this run cannot vouch for it.
def --env system-declined [what: string, pending: bool]: nothing -> nothing {
    system-skipped $what $pending --why "the root prompt was dismissed or refused, root was not entered"
    assert ($env.DOT_SYSTEM_PENDING? == true) $"system-declined: the run would end as if ($what) went through"
    $env.DOT_SYSTEM_RAN = false
}

export def --env pending-exit []: nothing -> nothing {
    assert ($EXIT_PENDING not-in [0 1]) $"pending-exit: ($EXIT_PENDING) reads as passed or failed"
    if $env.DOT_SYSTEM_PENDING? == true { exit $EXIT_PENDING }
}

# An apply's end, inside its guarded closure where DOT_SYSTEM_PENDING is still visible: exit 1 failed, 3 pending.
export def --env apply-finish [results: table]: nothing -> nothing {
    finish $results
    pending-exit
}

# A failed root step's FAILURES lines; one naming no system module gets "system layer" so user-only runs keep it.
export def stage-failures [ran: record, stage: string, runner: string]: nothing -> list<string> {
    assert ((stage-code $ran $stage) != 0) $"stage-failures: ($stage) went through"
    assert ($ran.run == null or $ran.run =~ $RUN_ID) $"stage-failures: names the log of ($ran.run | to nuon)"
    let lines = $ran.stages | where stage == $stage | get --optional 0.failures | default []
    if ($lines | is-not-empty) { return ($lines | each {|l| if (failure-is-system $l) { $l } else { $"system layer ($l)" } }) }
    let log = if $ran.run == null { $SYSTEM_STATE | path join runs } else { $SYSTEM_STATE | path join runs $"($ran.run).jsonl" }
    let fix = $"($SYSTEM_FIX) at a terminal; root's run log: ($log)"

    [(failure-line $"system layer ($stage)" null $"($runner) ($ENTRY) exited (stage-code $ran $stage), root recorded no failure" --fix $fix)]
}

# A step of a root entry into this run's failures and pending state: its code, null when the entry never reached it.
def --env stage-report [ran: record, stage: string]: nothing -> any {
    let code = stage-code $ran $stage
    assert (($code | describe) in [int nothing]) $"stage-report: ($stage) ended with ($code | to nuon), no exit code"
    if $code == $EXIT_PENDING { $env.DOT_SYSTEM_PENDING = true } else if $code not-in [0 null] {
        for l in (stage-failures $ran $stage (system-runner)) { fail $l }
    }
    $code
}

# The config step of a root entry, into this run's failures and pending state.
def --env config-report [ran: record]: nothing -> nothing {
    let unread = $ran.stages | get --optional stage | where $it not-in $REPORT_STAGES
    assert ($unread | is-empty) $"config-report: root reported steps nothing here reads: ($unread | str join ' ')"
    if (entry-declined $ran (system-runner)) { system-declined "system layer" true; return }
    if (stage-report $ran config) in [0 $EXIT_PENDING] { rm --force (pending-file) }
}

# What root's config stage needs from the user first: the unlocked secrets and the lfs objects.
def secrets-ready []: nothing -> nothing {
    assert ($env.FAILURES_FILE? | is-not-empty) "secrets-ready: a failed unlock would reach no FAILURES file"
    if (profile-has secrets) {
        try { yubikey-unlock } catch {|e|
            fail (failure-line "dot secrets unlock" null (cause-text (cause-from-error $e)))
        }
    }

    if (which git-lfs | is-not-empty) { lfs-pull }
}

# argv under timeout, killed kill_after past it: null when it went through, else why not and whether the bound hit.
def bounded-run [timeout: string, kill_after: string, argv: list<string>]: nothing -> any {
    assert ($argv | is-not-empty) "bounded-run: no command"
    assert ($timeout =~ '^[1-9]\d*[smhd]$') $"bounded-run: timeout reads ($timeout) as no bound"
    assert ($kill_after =~ '^[1-9]\d*[smhd]$') $"bounded-run: timeout reads ($kill_after) as no grace"
    let failed = try { ^timeout $"--kill-after=($kill_after)" $timeout ...$argv; null } catch {|e| $e }
    if $failed == null { return null }
    let timed_out = $failed.exit_code? == $EXIT_TIMED_OUT
    {timed_out: $timed_out, cause: (if $timed_out { $"ran past its ($timeout) bound, killed" } else { cause-text (cause-from-error $failed) })}
}

# nix profile under NIX_PROFILE_TIMEOUT; a run past it fails naming the bound.
def nix-profile [...args: string]: nothing -> nothing {
    assert (($args | length) > 1) $"nix-profile: ($args | str join ' ') names no package"
    let failed = bounded-run $NIX_PROFILE_TIMEOUT $NIX_PROFILE_KILL_AFTER [nix ...$NIX_FLAGS profile ...$args]
    if $failed != null { error make {msg: $failed.cause} }
}

# git lfs pull under its bound, retried after each of LFS_PULL_WAITS while it fails short of it.
def lfs-pull []: nothing -> nothing {
    assert ($LFS_PULL_WAITS | all { $in > 0sec }) $"lfs-pull: retries into the same stall: ($LFS_PULL_WAITS | str join ' ')"
    for wait in ($LFS_PULL_WAITS | append null) {
        let failed = bounded-run $LFS_PULL_TIMEOUT $LFS_PULL_KILL_AFTER [git -C $REPO ...$GIT_STALL_LIMITS ...$LFS_FILTER lfs pull]
        if $failed == null { return }

        if $failed.timed_out or $wait == null {
            fail (failure-line "git lfs pull" null $failed.cause)
            return
        }

        log-note $"git lfs pull failed, again in ($wait)"
        sleep $wait
    }
}

export def --env apply-run [system: bool, user: bool, force: bool]: nothing -> table {
    assert ($system or $user) "apply-run: neither layer asked for"
    assert (($env.DOT_LAYER? | default user) == user) "apply-run: the user's failures would go into root's state"
    failures-open
    secrets-ready

    if $system and (system-allowed) {
        $env.DOT_SYSTEM_RAN = true
        config-report (system-run config --force=$force)
    } else if $system and (admin) {
        system-skipped "system layer" true
    }

    if $user { link-run [] $force } else { [] }
}

export def --env unlink-run [mod: string]: nothing -> table {
    assert (($env.DOT_LAYER? | default user) == user) $"unlink-run: ($mod)'s records are the user's, not root's"
    let ctx = pipeline-load $REPO user
    let m = module-get $ctx $mod

    if ($m.native | is-empty) { error make {msg: $"($mod) only declares packages, there is nothing to unlink"} }
    failures-open

    let rows = [link theme] | each {|verb|
        let prev = (state-read $mod $verb).outputs
        let seen = observe-outputs $prev user
        # targets or json keys another module's record holds are forgotten, not removed
        let others = claims-others $verb [] [$mod]
        let known = {
            prev: $prev, seen: $seen, recorded: (recorded-hashes), repo: $REPO, targets: $others.targets, keys: $others.keys
        }
        {verb: $verb, prev: $prev, actions: (plan-module $mod [] $known)}
    }

    let recorded = $rows | get prev | flatten | get --optional target
    let strays = $rows | get actions | flatten | get --optional target | where $it not-in $recorded
    assert ($strays | is-empty) $"unlink-run: ($mod) never wrote ($strays | str join ' ')"

    plan-print ($rows | each {|r| {id: $"($mod) ($r.verb)", native: true, error: null, actions: $r.actions} }) unlink

    let outcomes = $rows | each {|r|
        let done = apply-module $r.actions $m.dir user
        state-write $mod $r.verb "" $r.actions $done $r.prev
        $done
    } | flatten

    let kept = $rows | get actions | flatten | where kind == drift
    if ($kept | is-not-empty) { log-warn $"left in place, changed since the last apply: ($kept.target | str join ' ')" }
    [{id: $mod, ok: ($outcomes | all { $in.ok }), outcomes: $outcomes, ms: 0, log: "", error: null}]
}

# Flatpak and nix packages apply --packages offers to remove: dropped (recorded, undeclared) and by_hand (unkept).
export def user-packages-undeclared [declared: record, platform: record]: nothing -> record {
    let none = {dropped: [], by_hand: []}

    let undeclared = with-env {DOT_LAYER: user} {
        let flatpaks = user-installed flatpak --read-only
        let nix = user-installed nix --read-only

        {
            flatpak: (if $flatpaks == null { $none } else {
                ledger-diff (ledger-get flatpak) ($declared.flatpak | columns) $flatpaks $platform.flatpak_keep
            })
            nix: (if $nix == null { $none } else { ledger-diff (ledger-get nix) $declared.nix $nix $platform.nix_keep })
        }
    }

    let apps_wanted = $undeclared.flatpak | values | flatten | where $it in ($declared.flatpak | columns)
    assert ($apps_wanted | is-empty) $"user-packages-undeclared: would remove declared flatpaks: ($apps_wanted | str join ' ')"
    let nix_wanted = $undeclared.nix | values | flatten | where $it in $declared.nix
    assert ($nix_wanted | is-empty) $"user-packages-undeclared: would remove declared nix packages: ($nix_wanted | str join ' ')"
    $undeclared
}

# Rustup, flatpak and nix as the user, installs and removals; returns what it could not install offline (online
# false), which waits for the next apply --packages.
def install-user [declared: record, platform: record, yes: bool, offer_by_hand: bool, online: bool]: nothing -> list<string> {
    assert ($NIXPKGS =~ '/[0-9a-f]{40}$') $"install-user: ($NIXPKGS) is no commit, nix would take whatever is newest"
    assert ($FLATHUB | str starts-with "https://") $"install-user: ($FLATHUB) hands out flathub's key in the clear"
    assert ($declared.nix | all { $in =~ '^[^\s#]+$' }) $"install-user: no name for a flake reference: ($declared.nix | to nuon)"
    assert ("" not-in ($declared.flatpak | columns)) "install-user: a flatpak without an app id"
    mut waiting = []

    if (which rustup | is-not-empty) {
        if $online {
            try { ^rustup default stable } catch {|e| fail $"rustup default stable: (cause-text (cause-from-error $e))" }
        } else if not (^rustup toolchain list | str contains "stable") {
            $waiting = $waiting | append "rustup stable"
        }
    }

    let complete = $declared.incomplete | is-empty

    if not $complete {
        fail $"ledger: not removing undeclared flatpak and nix packages, these modules declare none: ($declared.incomplete | str join ' ')"
    }

    let apps = $declared.flatpak | transpose app commit

    if (which flatpak | is-not-empty) {
        let exports = [($nu.home-dir | path join $FLATPAK_USER_EXPORTS) $FLATPAK_SYSTEM_EXPORTS]
        let dirs = $exports ++ ($env.XDG_DATA_DIRS? | default $DATA_DIRS_DEFAULT | split row ":") | uniq | str join ":"
        let deployed = {|app| ^flatpak info --user --show-commit $app | complete | if $in.exit_code == 0 { $in.stdout | str trim } else { "" } }
        let behind = with-env {XDG_DATA_DIRS: $dirs} { $apps | where {|a| (do $deployed $a.app) != $a.commit } | get app }

        if not $online and ($behind | is-not-empty) { $waiting = $waiting | append $"flatpak ($behind | str join ' ')" }

        with-env {XDG_DATA_DIRS: $dirs} {
            if ($apps | is-not-empty) and $online {
                if not (succeeds flatpak remote-add --user --if-not-exists flathub $FLATHUB) {
                    fail "flatpak remote-add --user flathub"
                } else {
                    for a in $apps {
                        if not ($a.commit =~ '^[0-9a-f]{64}$') { fail $"flatpak ($a.app): no pinned commit"; continue }
                        let now = do $deployed $a.app

                        if $now != $a.commit {
                            if $a.app in (^flatpak mask --user | lines | str trim) { ^flatpak mask --user --remove $a.app }

                            if $now == "" {
                                let refused = try { ^flatpak install --user --noninteractive flathub $a.app; null } catch {|e| $e }
                                if $refused != null { fail $"flatpak install --user ($a.app): (cause-text (cause-from-error $refused))"; continue }
                            }

                            try { ^flatpak update --user --noninteractive $"--commit=($a.commit)" $a.app } catch {|e|
                                fail $"flatpak update --user --commit=($a.commit) ($a.app): (cause-text (cause-from-error $e))"
                            }
                        }

                        try { ^flatpak mask --user $a.app } catch {|e| fail $"flatpak mask --user ($a.app): (cause-text (cause-from-error $e))" }
                    }
                }
            }

            let installed = user-installed flatpak

            if $installed != null {
                let declared_apps = $declared.flatpak | columns
                let keep = $platform.flatpak_keep

                ledger-remove flatpak $declared_apps $installed $keep $yes --offer-by-hand=$offer_by_hand --incomplete=(not $complete) {|dropped|
                    let masked = ^flatpak mask --user | lines | str trim
                    $dropped | where $it in $masked | each { ^flatpak mask --user --remove $in } | ignore
                    ^flatpak uninstall --user --noninteractive ...$dropped
                    ^flatpak uninstall --user --noninteractive --unused
                }
            }
        }
    }

    let before = user-installed nix

    if $before != null {
        let missing = $declared.nix | where $it not-in $before
        if ($missing | is-not-empty) and not $online { $waiting = $waiting | append $"nix ($missing | str join ' ')" }

        if ($missing | is-not-empty) and $online {
            try { nix-profile add ...($missing | each { $"($NIXPKGS)#($in)" }) } catch {|e|
                fail $"nix profile add ($missing | str join ' '): (cause-text (cause-from-error $e))"
            }
        }

        # a pin bump re-adds from the new commit; one that fails to add is missing next run, which adds it again
        let stale = if not $online { [] } else {
            try { nix-stale $NIXPKGS | where $it in $declared.nix } catch {|e|
                log-warn $"nix pin check: (cause-text (cause-from-error $e))"
                []
            }
        }

        if ($stale | is-not-empty) {
            try {
                ^nix ...$NIX_FLAGS profile remove ...$stale
                nix-profile add ...($stale | each { $"($NIXPKGS)#($in)" })
            } catch {|e| fail $"nix profile move to ($NIXPKGS): ($stale | str join ' '): (cause-text (cause-from-error $e))" }
        }

        let installed = if ($missing | is-empty) { $before } else { user-installed nix }

        if $installed != null {
            ledger-remove nix $declared.nix $installed $platform.nix_keep $yes --offer-by-hand=$offer_by_hand --incomplete=(not $complete) {|dropped|
                ^nix ...$NIX_FLAGS profile remove ...$dropped
            }
        }
    }

    $waiting
}

def --env install-begin []: nothing -> nothing {
    # failures-begin empties the file it is given
    assert ($env.DOT_RUN_FILE? | default "" | str ends-with ".jsonl") $"install-begin: would empty the run file '($env.DOT_RUN_FILE?)'"
    failures-begin ($env.DOT_RUN_FILE | str replace ".jsonl" ".install-failures")
}

# The install and packages steps of a root entry, into the install failures; the install step's code.
def --env install-report [ran: record]: nothing -> int {
    assert ($env.FAILURES_FILE? | default "" | str ends-with ".install-failures") "install-report: root's failures would land among the config's"
    if (entry-declined $ran (system-runner)) { system-declined "packages" false; return $EXIT_PENDING }
    let install = stage-report $ran install
    if ($ran.stages | where stage == packages and code != 0 | is-not-empty) {
        for l in (stage-failures $ran packages (system-runner)) { fail $l }
    }
    $install
}

# Rustup, flatpak and nix as the user, after root's entry so nothing slow sits between them; ctx: the user layer.
def --env install-user-run [ctx: record, yes: bool, offer_by_hand: bool]: nothing -> nothing {
    assert ($ctx.layer == user) $"install-user-run: the ($ctx.layer) layer's flatpak and nix"
    let offline = network-offline
    assert ($offline != "") "install-user-run: offline without a word on what it waits for"
    let waiting = install-user (modules-packages $ctx.modules $ctx.platform) $ctx.platform $yes $offer_by_hand ($offline == null)

    if ($waiting | is-not-empty) {
        log-note $"packages pending, ($offline) --packages: ($waiting | str join ', ')"
        $env.DOT_SYSTEM_PENDING = true
    }
}

# Ends the install failures into FAILURES.install: 0 when there are none, EXIT_ABORTED kept as it is.
def --env install-end [status: int = 0]: nothing -> int {
    assert ($status in [0 $EXIT_ABORTED]) $"install-end: ($status) would be lost, only an abort is kept"
    let failed = failures-take
    let published = $REPO | path join $FAILURES_INSTALL

    if ($failed | is-empty) and $status != $EXIT_ABORTED { rm --force $published; return 0 }
    $"($failed)\n" | save-atomic $published
    if $status == $EXIT_ABORTED { return $EXIT_ABORTED }
    print $"=== FAILED ===\n($failed)"
    1
}

export def --env install-run [user: bool, yes: bool, offer_by_hand: bool]: nothing -> int {
    assert (($env.DOT_LAYER? | default user) == user) "install-run: flatpak and nix would land in root's home"
    let system = not $user and (system-allowed)
    if not $user and not $system and (admin) { system-skipped "packages" false }
    install-begin
    if $system and (install-report (system-run install --yes=$yes)) == $EXIT_ABORTED { return (install-end $EXIT_ABORTED) }
    install-user-run (pipeline-load $REPO user) $yes $offer_by_hand
    install-end
}

def pending-file []: nothing -> path {
    assert (($env.DOT_LAYER? | default user) == user) "pending-file: root keeps no list of what waits for root"
    state-dir | path join system-pending
}

# What earlier runs left of the system layer for the next apply, each named once.
export def pending-read []: nothing -> list<string> {
    file-lines (pending-file) | uniq
}

export def --env system-part [target: string]: nothing -> nothing {
    assert ($target =~ '^\S+$') $"system-part: ($target | to nuon) names no setting"
    let runner = if $env.DOT_SYSTEM? == "skip" { null } else { root-runner }
    let ran = if $runner == null { null } else { with-env {DOTFILES_ROOT_RUNNER: $runner} { system-run config } }

    # only a missing runner or a declined prompt leaves it pending: a root step that ran and failed is a failure
    if $ran != null and not (entry-declined $ran $runner) {
        # root's config converges the whole system layer, so a clean one clears the pending list, as config-report does
        if (stage-report $ran config) in [0 $EXIT_PENDING] { rm --force (pending-file); return }
        error make {msg: $"($target): stored, its system part failed as root; dot log says why"}
    }

    pending-add $target
    log-note $"($target): system part pending, runs on the next dot apply"
}

# Why root's last `apply` does not vouch for the system layer, null if it does; awaited excuses a clean pending install.
export def stages-due [report: any, awaited: bool = false]: nothing -> any {
    let stages = try { $report.stages | select stage code } catch { return "left no report, it did not finish" }
        | merge ($report.stages | each {|s| {failures: ($s.failures? | default [])} })

    let unsettled = $stages | where {|s|
        $s.code != 0 and not ($awaited and $s.stage == install and $s.code == $EXIT_PENDING and ($s.failures | is-empty))
    }

    if ($unsettled | is-not-empty) { return $"ended ($unsettled | each { $'($in.stage) with ($in.code)' } | str join ', ')" }
    if "config" not-in $stages.stage { return $"ran no config step \(($stages.stage | str join ', ')\)" }
}

# What an unprivileged system plan shows root has to do; a secreted module's undos are silent, its secrets are root's.
export def plan-due [planned: table, secreted: list<string> = []]: nothing -> list<string> {
    let nameless = $planned | where {|m| $m.actions | any {|a| ($a.target | default "") == "" } } | get --optional id
    assert ($nameless | is-empty) $"plan-due: an action without a target in ($nameless | str join ' ')"
    let mute = $planned | where error == "" | get --optional id
    assert ($mute | is-empty) $"plan-due: a failed plan without a word: ($mute | str join ' ')"
    let errors = $planned | where error != null | each { $"($in.id): ($in.error)" }

    let actions = $planned | each {|m| $m.actions | each {|a|
        let d = $a.decl

        let silent = $a.kind in [skip unreadable] or ($a.kind in [exec step] and (
            not (action-recorded $d) or ($d.creates? != null and (dir-hidden ($d.creates | path dirname)))
        )) or ($m.id in $secreted and ($a.kind in $UNDO_KINDS or ($a.kind == disable and $d.state? != disabled)))

        if not $silent { $"($m.id): ($a.kind) ($a.target)" }
    } } | flatten

    $errors ++ $actions
}

# Why a sync has to enter root, empty when all shows it converged; unknown is a reason, the pending of modules no root
# entry settles is not.
export def system-due [checks: list<record>, facts: record, settled_elsewhere: list<string> = []]: nothing -> list<string> {
    assert ($facts | is-not-empty) "system-due: no fact was read"
    let mute = $checks | where {|r| $r.level != ok and ($r.text? | default "") == "" } | get --optional check
    assert ($mute | is-empty) $"system-due: a finding without a word: ($mute | str join ' ')"
    let unsettled = $IDLE_CHECKS | each {|name|
        let rows = $checks | where check == $name
        if ($rows | is-empty) { return $"($name): not checked" }

        let open = $rows | where {|r|
            $r.level != ok and not ($name == packages and $r.level == note) and not ($name == pending and (pending-id $r.text) in $settled_elsewhere)
        }

        $open | get --optional 0 | if $in != null { $"($name): ($in.text)" }
    } | compact

    $unsettled ++ ($facts | items {|reason, found|
        if $found == true { $reason } else if $found not-in [false null []] { $"($reason): (names-shown ([$found] | flatten) $DUE_SHOWN)" }
    } | compact)
}

# The failures only root can clear: FAILURES.config's system layer lines and every FAILURES.install line.
export def failures-system [config: path, install: path]: nothing -> list<string> {
    assert ($config != $install) $"failures-system: ($config) read twice"
    assert ([$config $install] | all { path basename | str starts-with "FAILURES" }) $"failures-system: ($config) and ($install) hold no failures"
    (file-lines $config | where {|l| failure-is-system $l }) ++ (file-lines $install)
}

# Pending modules (either layer) with only pacman packages, every missing one awaited; ctx: the system layer.
def pending-awaited [ctx: record, awaited: list<string>]: nothing -> list<string> {
    assert ($ctx.layer == system) $"pending-awaited: the ($ctx.layer) layer's packages"
    assert ("" not-in $awaited) "pending-awaited: a package without a name never arrives"
    if ($awaited | is-empty) { return [] }
    let ids = pending-recorded | each {|l| pending-id $l } | uniq
    let modules = $ctx.modules | where id in $ids

    if ($modules | is-empty) { return [] }

    let declared = with-env {DOT_LAYER: system} { modules-packages-each $modules $ctx.platform }
        | where {|p| $p.ok and ($p.flatpak | is-empty) and ($p.nix | is-empty) }

    let absent = (packages-absent ($declared | select id pacman | insert flatpak [] | insert nix [])).pacman

    $declared | where {|p|
        let missing = $p.pacman | where $it in $absent
        ($missing | is-not-empty) and ($missing | all { $in in $awaited })
    } | get id
}

# Why an upgrade pass is due by checkupdates' exit code, null when it found nothing to upgrade; no answer is a reason.
export def upgrades-due [exit_code: any]: nothing -> any {
    assert (($exit_code | describe) in [int nothing]) $"upgrades-due: ($exit_code | to nuon) is no exit code"
    if $exit_code == $CHECKUPDATES_NONE { return null }
    if $exit_code == null { return "checkupdates is not installed" }
    if $exit_code == 0 { "package upgrades are available" } else { $"checkupdates exited ($exit_code), the mirrors' state is unknown" }
}

def system-inputs-file []: nothing -> path {
    with-env {DOT_LAYER: user} { state-dir } | path join $SYSTEM_INPUTS
}

# Keeps a converged system plan's inputs, each with root's record now, for the next plan's --converged.
def system-inputs-save [inputs: any]: nothing -> nothing {
    if $inputs == null { return }
    let strays = $inputs | items {|id, input| if $input !~ $INPUT_HASH { $id } } | compact
    assert ($strays | is-empty) $"system-inputs-save: no hash of what ($strays | str join ' ') read"

    let kept = with-env {DOT_LAYER: system} {
        $inputs | items {|id, input| {id: $id, input: $input, root: (state-read $id system).input} } | where root != ""
    } | each {|r| [$r.id {input: $r.input, root: $r.root}] } | into record

    let unread = $kept | items {|id, record| if $record.root !~ $INPUT_HASH { $id } } | compact
    assert ($unread | is-empty) $"system-inputs-save: root's record holds no hash of ($unread | str join ' ')"
    let file = system-inputs-file
    dir-create ($file | path dirname)
    $kept | to nuon | save-atomic $file
}

# system-due's facts and the system plan's inputs; a plain def, so its DOT_LAYER stays in here.
def system-facts [ctx: record]: nothing -> record {
    assert ($ctx.layer == system) $"system-facts: the ($ctx.layer) layer says nothing of root's"
    $env.DOT_LAYER = "system"
    let awaited = mirror-awaits
    let declared = modules-packages $ctx.modules $ctx.platform
    # {} without a readable record of system-inputs-save's
    let kept = try { open --raw (system-inputs-file) | from nuon } catch { null }
    let converged = if ($kept | describe | str starts-with "record") { $kept } else { {} }
    let planned = pipeline-plan $ctx system [] false --converged $converged
    assert ($planned | is-not-empty) "system-facts: an empty plan reads as a converged system layer"
    let secrets_handed = file-trim $SYSTEM_SECRETS_DIGEST null

    let facts = {
        "system part pending": (with-env {DOT_LAYER: user} { pending-read })
        "migrations pending": (migrations-pending $REPO system | get id)
        "undeclared packages": (packages-convergence $declared.pacman $ctx.platform.packages_keep).remove
        "modules declaring no packages": $declared.incomplete
        "the system secrets differ from what root was last handed": (
            $secrets_handed != (system-secrets-digest $REPO $ctx.platform.facts.wireguard?)
        )
        "the config failure banner is up": ($CONFIG_ISSUE | path exists)
        "failures of the system layer": (failures-system $FAILURES_PUBLISHED ($REPO | path join $FAILURES_INSTALL))
        "root's last entry": (stages-due (try { open $SYSTEM_STAGES } catch { null }) ($awaited | is-not-empty))
        "the system plan": (plan-due $planned ($ctx.modules | where {|m| $m.meta.secrets? | default [] | is-not-empty } | get id))
        "the machine's platform files changed since root's last clean entry": (platform-edited (
            [$PLATFORM_NAME_FILE $ctx.platform.file? $ctx.platform.options_file?] | compact | where ($it | str starts-with "/etc/")
        ) (try { ls (system-inputs-file) | get 0.modified } catch { null }))
    }

    {
        facts: $facts, awaiting: $awaited
        # a module that waits only on the mirror's next build, or on what only the user layer settles (steam open)
        settled_elsewhere: ((pending-awaited $ctx $awaited) ++ (pending-user-only (pending-layer-lines user) (pending-layer-lines system)) | uniq)
        inputs: ($planned | where native and error == null and input != "" | each {|r| [$r.id $r.input] } | into record)
    }
}

# system-due on this machine, then checkupdates only when nothing else is due: {due, inputs}.
def system-due-now []: nothing -> record {
    assert ($CHECKUPDATES_TIMEOUT_S > 0) "system-due-now: timeout takes 0 for no bound"
    let read = try {
        # its own scope keeps DOT_LAYER=system out of the doctor's checks, which read the user's profile and state
        let ctx = do { pipeline-load $REPO system }
        assert (($env.DOT_LAYER? | default user) == user) "system-due-now: the system layer's scope leaked into the doctor's checks"
        let both = [{|| doctor-checks --system-ctx $ctx } {|| system-facts $ctx }] | par-each --keep-order {|c| do $c }
        {due: (system-due $both.0 $both.1.facts $both.1.settled_elsewhere), inputs: $both.1.inputs, awaiting: $both.1.awaiting}
    } catch {|e| {due: [$"the system layer's state could not be read: ($e.msg)"], inputs: null, awaiting: []} }

    if ($read.due | is-not-empty) { return ($read | reject awaiting) }
    let code = if (which checkupdates | is-empty) { null } else { (^timeout $CHECKUPDATES_TIMEOUT_S checkupdates | complete).exit_code }
    let upgrade = upgrades-due $code

    # root's own database is as old as its last entry: only the copy checkupdates just synced shows a newer build
    let arrived = if $upgrade != null or ($read.awaiting | is-empty) { null } else {
        let db = $env.CHECKUPDATES_DB? | default --empty $"($env.TMPDIR? | default --empty /tmp)/checkup-db-(^id -u)/"
        let listed = do { ^pacman -Slq --dbpath $db } | complete
        awaited-arrived $read.awaiting (if $listed.exit_code == 0 { $listed.stdout | lines } else { null })
    }

    $read | reject awaiting | update due ([$upgrade $arrived] | compact)
}

# Why awaited packages make root due, null while the synced databases lack them all; no listing is a reason.
export def awaited-arrived [awaiting: list<string>, listed: any]: nothing -> any {
    assert ("" not-in $awaiting) "awaited-arrived: a package without a name never arrives"
    assert ($listed == null or ($listed | describe | str starts-with "list")) $"awaited-arrived: ($listed | describe) is no listing"
    if ($awaiting | is-empty) { return null }
    if $listed == null { return "the mirror's database could not be read for the awaited packages" }
    let arrived = $awaiting | where $it in $listed
    if ($arrived | is-not-empty) { $"the mirror carries awaited packages now: (names-shown $arrived $DUE_SHOWN)" }
}

# The files edited after since (null: all); root reads platform files under /etc, which no root copy compare sees.
export def platform-edited [files: list<string>, since: any]: nothing -> list<string> {
    assert ($files | all { str starts-with "/" }) $"platform-edited: a relative path among ($files | str join ' ')"
    assert (($since | describe) in [datetime nothing]) $"platform-edited: ($since | to nuon) is no time"
    $files | where {|f|
        let modified = try { ls $f | get 0.modified } catch { null }
        $modified != null and ($since == null or $modified > $since)
    }
}

# The line before a root entry: why root is entered, the first reason and how many more.
export def system-due-line [due: list<string>]: nothing -> string {
    assert ($due | is-not-empty) "system-due-line: enters root for nothing"
    let first = $due | first | lines | get --optional 0 | default ""
    assert ($first != "") $"system-due-line: a reason without a word: ($due | to nuon)"
    let more = if ($due | length) > 1 { $", (($due | length) - 1) more" } else { "" }
    $"system layer: entering root for ($first)($more)"
}

# dot sync after its pull; root is entered only when system-due-now finds a reason, or with system.
export def --env update-run [yes: bool, system: bool]: nothing -> record {
    assert (($env.DOT_LAYER? | default user) == user) "update-run: the user's migrations would run in root's state"
    assert ($INTERNAL | path exists) $"update-run: no ($INTERNAL), the modules' update verbs would never run"
    migrations-run $REPO user | ignore
    failures-open
    secrets-ready
    let config_failures = $env.FAILURES_FILE
    install-begin
    assert ($env.FAILURES_FILE != $config_failures) "update-run: the packages' failures would land among the config's"

    if (system-allowed) {
        let due = if $system { {due: ["dot sync --system"], inputs: null} } else {
            pipeline-progress "system layer: checking what is due"
            system-due-now
        }

        if ($due.due | is-empty) {
            log-info "system layer: nothing to do, root not entered; dot sync --system enters it anyway"
            system-inputs-save $due.inputs
        } else {
            log-debug $"system layer due: ($due.due | str join '; ')"
            pipeline-progress (system-due-line $due.due)
            $env.DOT_SYSTEM_RAN = true
            let ran = system-run sync --yes=$yes

            if (install-report $ran) == $EXIT_ABORTED {
                let code = install-end $EXIT_ABORTED
                run-journal
                exit $code
            }

            # now, not after the user's installs: an interrupt in those must not lose a failed config step
            let installing = $env.FAILURES_FILE
            $env.FAILURES_FILE = $config_failures
            config-report $ran
            $env.FAILURES_FILE = $installing

            # pending only on the mirror's next build is settled; config ended 0, so no system verb waits
            if $ran.code in [0 $EXIT_PENDING] and (stages-due {stages: $ran.stages} (mirror-awaits | is-not-empty)) == null {
                system-inputs-save $due.inputs
            }
        }
    } else if (admin) {
        system-skipped "packages" false
        system-skipped "system layer" true
    }

    # loaded once for both: root is done, and the user's flatpak and nix installs change no module's detect
    let ctx = pipeline-load $REPO user --progress
    install-user-run $ctx $yes false
    let install = install-end
    failures-open
    let results = link-run [] false --ctx $ctx
    try { ^(nu-bin) --no-config-file $INTERNAL update } catch { log-warn "update: a module's update verb failed, see dot log" }
    {install: $install, results: $results}
}

export def managed-drift []: nothing -> table {
    assert (($env.DOT_LAYER? | default user) == user) "managed-drift: root's records are not this user's"
    # apply reruns part of link or theme live, whose records hold the same files: its own goes stale
    let records = module-records | where verb != apply | each { {id: $in.id, outs: ($in.record.outputs? | default [])} }

    # one observation for every record: one stat, one readlink and one systemctl for the lot
    let every = $records | get outs | flatten
    let nameless = $records | where {|r| $r.outs | any {|o| ($o.target? | default "") == "" } } | get --optional id
    assert ($nameless | is-empty) $"managed-drift: a record without its target: ($nameless | str join ' ')"
    let written = $every | outputs-hashes
    let seen = observe-outputs $every user

    $records | each {|r|
        $r.outs | each {|o|
            let obs = $seen.paths | get --optional $o.target

            let state = match $o.kind {
                "file" => (output-file-state $o $obs $REPO ($written | get --optional $o.target))
                "link" => (if ($obs.type? | default "") == "" { "missing" } else if $obs.link != $o.source { "relinked" } else { null })
                "unit" => {
                    let now = $seen.units | get --optional $o.target
                    if (unit-state-holds ($o.state? | default enabled) $now) { null } else { $now | default missing }
                }
                _ => null
            }

            if $state == null { null } else { {module: $r.id, target: $o.target, drift: $state, pending: ($o.kind == "unit" or $state == "missing")} }
        } | compact
    } | flatten
}
