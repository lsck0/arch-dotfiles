#!/usr/bin/nu --no-config-file
# Root's one entry: re-execs under one flock and interruptible.sh, only from the root-owned copy.

use std/assert
use log.nu *
use state.nu [
    SYSTEM_REPO SYSTEM_STATE NU_ROOT EMPTY_SKEL EXIT_ABORTED EXIT_PENDING INSTALL_PASS_FILE CONFIG_ISSUE PENDING_ISSUE ADMIN_GROUP
    process-running tmp-dir-run files-under group-exists save-atomic file-lines
]
use pipeline.nu [PACMAN_UNMET module-get module-readers pipeline-load pipeline-plan pipeline-apply pending-save barriers-run]
use options.nu [ROOT_OPTIONS_DIR option-target-parse option-store-check options-file-set]
use platform.nu [platform-load platform-target platform-update]
use modules.nu [modules-packages]
use ledger.nu [
    packages-convergence packages-orphans-remove ledger-get ledger-set ledger-packages ledger-units awaited-names lsck0-built
    LEDGER_AWAITED LSCK0_DB
]
use preserve.nu [tty-confirm]
use migrate.nu [migrations-run]
use system.nu [
    system-unpack system-secrets secrets-digest bootstrap-const signature-signer ENTRY FINGERPRINT_VALUE SYSTEM_STAGES
    SYSTEM_SECRETS_DIGEST RUN_ID
]
use cli.nu [supervise self-argv crash-capture crash-retire]
use cause.nu [cause-from-error cause-from-output cause-text failure-line argv-text]
use profile.nu [PROFILE_CUSTOM profile-names profile-file profile-file-capabilities profile-owner-grant profile-copy]
use ../../platforms/homelab.nu [HOMELAB]
use homelab.nu [LSCK0_SECTION LSCK0_DB_URL LSCK0_PROBE_TIMEOUT_S]

const EXIT_FAILURES = 1
const OFFLINE_WAIT_S = 120
# the mirror answers 429 past its per-ip budget: the wait grows 5s per try up to a minute, about 35 minutes in all
const DOWNLOAD_TRIES = 40
const LOGIN_UID_MIN = 1000
const USERNAME_PATTERN = '^[a-z_][a-z0-9_-]{0,31}$'
const OFFLINE_TRIES = 3
const DOWNLOAD_BACKOFF_STEP = 5sec
const DOWNLOAD_BACKOFF_MAX = 1min
const DOWNLOAD_ERRORS = ('(?i)failed retrieving file|failed to retrieve some files|failed to synchronize|could not resolve'
    + '|returned error: (403|429|5\d\d)|timed? ?out|too slow|connection (refused|reset)|could not connect|network is unreachable')
const PACMAN_LOCK = "/var/lib/pacman/db.lck"
const PACMAN_KEYRING = "/etc/pacman.d/gnupg/pubring.gpg"
const PACMAN_CONF = "/etc/pacman.conf"
const ADDUSER_BIN = "/usr/local/bin/adduser-dotfiles"
# root's sudo re-exec, then `--profile p` or `--profile=p` as adduser's second positional; other argv passes as is
const ADDUSER_WRAPPER = '#!/bin/sh
[ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
case "$2" in
--profile) [ $# = 3 ] && set -- "$1" "$3" ;;
--profile=*) [ $# = 2 ] && set -- "$1" "${2#--profile=}" ;;
esac
exec @NU@ --no-config-file @ENTRY@ adduser "$@"
'
const NOT_ON_MIRROR = "not on the mirror"
# curl's %{http_code} when no http answer came at all
const HTTP_NO_ANSWER = "000"
# what one root entry runs for `apply <sha> <stage>`, in order, each from the unpacked copy
const STAGES = {install: [install packages], config: [config], sync: [install packages config]}
const PACKAGES_FAILED = "removing undeclared packages"
# what a step of a root entry failed with, read back by stages-run
const FAILURES = $SYSTEM_STATE | path join FAILURES
# a tmpfs: the handed secrets never reach a disk
const RUN_TMP = "/run"
# the steps with a lock and a run of their own
const ENTRIES = [install config packages module migrate]
const PHASES = [early install]
const ROOT_HOME = "/root"

def repo-guard []: nothing -> path {
    let repo = $env.FILE_PWD | path dirname | path dirname
    if not (is-admin) { error make {msg: "run as root"} }

    if $repo != $SYSTEM_REPO or (^stat -c '%u %a' $repo | str trim) != "0 755" {
        error make {msg: $"runs only from a root-owned ($SYSTEM_REPO), not ($repo)"}
    }

    $repo
}

# Verbatim argv, always through /usr/bin/nu and the root copy.
def locked []: nothing -> nothing {
    let args = self-argv | skip until { $in | str ends-with $ENTRY } | skip 1
    assert ($args | is-not-empty) $"locked: no command after ($ENTRY) to run again under the lock"
    assert ($NU_ROOT | str starts-with "/") $"locked: root would look ($NU_ROOT) up in a PATH"
    supervise --lock ($SYSTEM_STATE | path join lock) --argv [$NU_ROOT --no-config-file ($SYSTEM_REPO | path join $ENTRY) ...$args]
}

# Inherits only a run file inside root's own runs dir, so no environment handed to root picks the file it appends to.
def --env run-open [name: string]: nothing -> nothing {
    assert ($name != "") "run-open: a run of no command"
    let inherited = $env.DOT_RUN_FILE? | default ""
    let id = $env.DOT_RUN_ID? | default ""
    if $id =~ $RUN_ID and $inherited == (runs-dir | path join $"($id).jsonl") and ($inherited | path exists) { return }
    run-begin $name
    assert (($env.DOT_RUN_FILE | path dirname) == (runs-dir)) $"run-open: ($env.DOT_RUN_FILE) is not in root's runs dir"
}

# The guard, the lock, --unattended and the run file every locked entry starts with; returns the root copy.
def --env entry-begin [name: string, unattended: bool = false]: nothing -> path {
    assert ($name in $ENTRIES) $"entry-begin: ($name) is none of ($ENTRIES | str join ', ')"
    let repo = repo-guard
    assert ($repo == $SYSTEM_REPO) $"entry-begin: root would run ($repo)"
    locked
    if $unattended { $env.DOTFILES_UNATTENDED = "1" }
    run-open $name

    $repo
}

def --env failures-end [what: string]: nothing -> nothing {
    assert ($what != "") "failures-end: a step without a name"
    let failed = failures-take

    if ($failed | is-not-empty) {
        print --stderr $"=== system FAILED ===\n($failed)"
        exit $EXIT_FAILURES
    }

    log-info $"($what) done"
}

# --needed would still list installed ones; a group counts by its missing members.
def packages-wanted [names: list<string>]: nothing -> list<string> {
    assert ($names | all { $in !~ '^-|^$|\s' }) $"packages-wanted: pacman reads an option in ($names | where $it =~ '^-|^$|\s' | to nuon)"
    let groups = ^pacman -Sgg | lines | parse "{group} {name}" | where group in $names
    let installed = ^pacman -Qq | lines
    let plain = $names | where $it not-in $groups.group
    let unmet = if ($plain | is-empty) { {exit_code: 0, stdout: ""} } else { ^pacman -T ...$plain | complete }

    if $unmet.exit_code not-in [0 $PACMAN_UNMET] {
        error make {msg: (cause-text (cause-from-output "pacman -T" $unmet.exit_code $unmet.stderr))}
    }

    let missing = $unmet.stdout | lines
    let provided = $plain | where $it not-in $installed and $it not-in $missing

    let wanted = $missing ++ (provides-dropped $provided) ++ ($groups | where name not-in $installed | get name | uniq)
    assert ($wanted | all { $in !~ '^-|^$|\s' }) $"packages-wanted: no package name in ($wanted | to nuon)"
    $wanted
}

# A package's Provides names, versions cut: "a=1.0  b" is [a b], "None" none.
def provides-names [info: string]: nothing -> list<string> {
    let provided = $info | parse --regex '(?m)^Provides\s+: (?<p>.*)$' | get --optional p.0 | default "None" | split row --regex '\s+'
        | where $it != "None" and $it != "" | each { str replace --regex '[<>=].*' '' }
    assert ($provided | all { $in !~ '[<>=]' }) $"provides-names: a version left in ($provided | str join ' ')"
    $provided
}

# Names only another package provides, whose repo version no longer does: the upgrade would drop them, so the
# package of that exact name is installed beside it. A provider no repo has (an own -git build) keeps them.
export def provides-dropped [names: list<string>]: nothing -> list<string> {
    if ($names | is-empty) { return [] }
    assert ($names | all { $in !~ '^-|^$' }) $"provides-dropped: pacman reads an option in ($names | str join ' ')"
    let providers = ^pacman -Qi | split row "\n\n" | where $it != "" | each {|info|
        {name: ($info | parse --regex '(?m)^Name\s+: (?<n>\S+)' | get n.0), provides: (provides-names $info)}
    }
    assert ($providers | is-not-empty) "provides-dropped: pacman -Qi names no installed package"

    $names | where {|name|
        let by = $providers | where $name in $it.provides | get name
        let repo = $by | each {|p| ^pacman -Si $p | complete } | where exit_code == 0
        let exact = (^pacman -Si $name | complete).exit_code == 0
        $exact and ($by | is-not-empty) and ($repo | length) == ($by | length) and ($repo | all {|r| $name not-in (provides-names $r.stdout) })
    }
}

# Keeps pacman's stderr to tell a download error from the rest; stdout stays the tty for the bars.
def --wrapped pacman-try [...args: string]: nothing -> record {
    assert ($args | is-not-empty) "pacman-try: pacman with nothing to do"
    let err = mktemp --tmpdir
    let code = try { ^pacman ...$args e> $err; 0 } catch {|e| $e.exit_code? | default 1 }
    let text = open --raw $err

    rm --force $err
    assert (not ($err | path exists)) $"pacman-try: ($err) left behind"
    if ($text | is-not-empty) { print --stderr --no-newline $text }
    let ok = $code == 0
    # pacman names who breaks or lacks a dependency on stdout, the tty: a resolve-only rerun brings it into the failure
    let text = if $ok or $text !~ 'could not satisfy dependencies' { $text } else {
        let why = ^pacman ...$args --print | complete | get stdout | lines
            | where $it =~ "breaks dependency|unable to satisfy dependency"
        [$text ...$why] | str join "\n"
    }
    {
        ok: $ok, code: $code, text: $text
        download: (not $ok and $text =~ $DOWNLOAD_ERRORS), refused: (not $ok and $text =~ 'returned error: (403|429)')
    }
}

# The FAILURES line of a pacman run that failed: the command, its exit code and its last stderr lines.
export def pacman-failure [what: string, args: list<string>, code: int, stderr: string, --tries: int]: nothing -> string {
    assert ($what != "") $"pacman-failure: a failure of nothing, exit ($code)"
    assert ($code != 0) $"pacman-failure: ($what) went through"
    assert ($tries == null or $tries > 0) $"pacman-failure: ($what) failed after ($tries) tries"
    let cause = cause-text (cause-from-output (argv-text [pacman ...$args]) $code $stderr)
    let text = if $tries == null { $cause } else { $"download failed ($tries) times, the last: ($cause)" }
    failure-line pacman $what $text
}

# EXIT_ABORTED when a download never got through, EXIT_FAILURES on any other error.
def --wrapped pacman-retry [what: string, tries: int, ...args: string]: nothing -> nothing {
    assert ($tries >= 1) $"pacman-retry: ($what) with ($tries) tries"
    mut try = 1

    loop {
        assert ($try <= $tries) $"pacman-retry: ($what) at try ($try) of ($tries)"
        let r = pacman-try ...$args
        if $r.ok { return }
        if not $r.download { fail (pacman-failure $what $args $r.code $r.text); exit $EXIT_FAILURES }
        if $try >= $tries { fail (pacman-failure $what $args $r.code $r.text --tries $tries); exit $EXIT_ABORTED }
        let wait = [($DOWNLOAD_BACKOFF_STEP * $try) $DOWNLOAD_BACKOFF_MAX] | math min
        let why = if $r.refused { "the mirror refused it (403/429), likely a rate ban, so waiting it out" } else { "the network or a mirror dropped" }

        log-warn $"($what): download failed, ($why), try ($try)/($tries), again in ($wait)"
        sleep $wait

        $try += 1
    }
}

# Whether the lab's mirror gave no http answer at all; a 403 or 429 is an answer, which pacman-retry waits out.
def mirror-silent []: nothing -> bool {
    assert ($LSCK0_DB_URL =~ '^https?://') $"mirror-silent: curl reads ($LSCK0_DB_URL) as a file"
    let probe = ^curl -s -m $LSCK0_PROBE_TIMEOUT_S -r 0-0 -o /dev/null -w "%{http_code}" $LSCK0_DB_URL | complete
    ($probe.stdout | str trim) == $HTTP_NO_ANSWER
}

# Names [lsck0] lacks: awaited while its database predates their first ask, failed once a later build still lacks them.
export def mirror-awaited [names: list<string>, recorded: list<string>, built: any, now: datetime]: nothing -> record {
    let known = $recorded | parse "{name} {asked}"
    let record = $names | each {|n| $"($n) ($known | where name == $n | get --optional 0.asked | default ($now | format date '%+'))" }
    let awaited = awaited-names $record $built
    assert ($awaited | all { $in in $names }) $"mirror-awaited: awaits what nobody asked for: ($awaited | str join ' ')"
    assert (($record | length) == ($names | length)) $"mirror-awaited: ($record | length) records for ($names | length) names"
    {awaited: $awaited, failed: ($names | where $it not-in $awaited), record: $record}
}

# What `apply` exits with for its stages' codes: an aborted install first, then a failure, then pending.
export def stages-exit [codes: list<int>]: nothing -> int {
    if $EXIT_ABORTED in $codes { return $EXIT_ABORTED }
    if ($codes | any { $in not-in [0 $EXIT_PENDING] }) { return $EXIT_FAILURES }
    let code = if $EXIT_PENDING in $codes { $EXIT_PENDING } else { 0 }
    assert (($code == 0) == ($codes | all { $in == 0 })) $"stages-exit: ($code) for ($codes | to nuon)"
    $code
}

# A step's body under crash capture: an error becomes the step's line in failures, a PANIC record and root's crash.json,
# never only the stderr of a sudo child nobody may see. stages-run retires the crash once the step goes through.
export def step-guarded [step: string, failures: path, body: closure]: nothing -> nothing {
    assert ($step != "") "step-guarded: a step without a name"
    assert ($failures | str starts-with "/") $"step-guarded: ($failures) depends on the working directory"
    try { do $body } catch {|err|
        let crash = crash-capture $"system ($step)" $err
        if $crash.text != null { $"(failure-line $"system layer ($step)" null $crash.text)\n" | save --append $failures }
        # the failure is recorded by now
        assert ($crash.code != 0) $"step-guarded: ($step) failed and would exit 0"
        exit $crash.code
    }
}

# Runs stage's steps from the unpacked copy, each its own process under this one's lock; an aborted install ends them.
def stages-run [stage: string, secrets: path, unattended: bool, force: bool, yes: bool]: nothing -> table {
    assert ($stage in $STAGES) $"stages-run: ($stage) is none of ($STAGES | columns | str join ', ')"
    assert ($secrets | path exists) $"stages-run: no secrets at ($secrets) to hand to config"
    let entry = $SYSTEM_REPO | path join $ENTRY
    mut rows = []

    for step in ($STAGES | get $stage) {
        if ($rows | any { $in.code == $EXIT_ABORTED }) { break }
        "" | save --force $FAILURES
        let flags = [--unattended=($unattended)] ++ (if $step == "config" { [--force=($force)] } else { [--yes=($yes)] })

        let code = span $"stage ($step)" {} {
            try {
                if $step == "config" { open --raw $secrets | ^$NU_ROOT --no-config-file $entry $step ...$flags } else {
                    ^$NU_ROOT --no-config-file $entry $step ...$flags
                }
                0
            } catch {|e| $e.exit_code? | default 1 }
        }

        if $code in [0 $EXIT_PENDING] { crash-retire $"system ($step)" }
        let lines = file-lines $FAILURES
        let lines = if $step == "packages" and $code != 0 and ($lines | is-empty) { [$"($PACKAGES_FAILED): exited ($code)"] } else { $lines }

        $rows = $rows | append {stage: $step, code: $code, failures: $lines}
    }

    let aborted = $rows | any { $in.code == $EXIT_ABORTED }
    assert ($aborted or $rows.stage == ($STAGES | get $stage)) $"stages-run: ($stage) ran only ($rows.stage | str join ' ')"

    $rows
}

# pacman -Sp's complaints: targets no repo has, and unsatisfied dependencies with who needs them (those on stdout).
export def sync-errors-parse [output: list<string>]: nothing -> record {
    {
        not_found: ($output | parse "error: target not found: {name}" | get name | uniq)
        unsatisfied: ($output | parse --regex "unable to satisfy dependency '(?<dep>[^']+)' required by (?<by>\\S+)" | uniq)
    }
}

# The targets whose dependency closure does not resolve, found by halving: a half that resolves is cleared whole.
export def packages-culprits [targets: list<string>, probe: closure]: nothing -> list<string> {
    if ($targets | is-empty) or (do $probe $targets).ok { return [] }
    if ($targets | length) == 1 { return $targets }
    let half = ($targets | length) // 2
    # both halves shorter than the whole, so the recursion ends
    assert ($half in 1..<($targets | length)) $"packages-culprits: a half of ($half) of ($targets | length) targets"
    (packages-culprits ($targets | first $half) $probe) ++ (packages-culprits ($targets | skip $half) $probe)
}

# Drops targets until probe (pacman -Sp) resolves the rest; a round that drops none leaves it to the install pass.
export def packages-resolve [targets: list<string>, probe: closure]: nothing -> record {
    mut kept = $targets
    mut dropped = []

    while ($kept | is-not-empty) {
        let current = $kept
        let r = do $probe $current

        if $r.ok { break }
        let found = sync-errors-parse $r.output
        let direct = $found.unsatisfied | where by in $current

        let gone = if ($found.not_found | is-not-empty) {
            $found.not_found | each {|n| {name: $n, why: $NOT_ON_MIRROR} }
        } else if ($direct | is-not-empty) {
            $direct | each {|d| {name: $d.by, why: $"needs ($d.dep), which no repo has"} }
        } else if ($found.unsatisfied | is-not-empty) {
            let deps = $found.unsatisfied | each { $"($in.dep) \(for ($in.by)\)" } | str join ", "
            packages-culprits $current $probe | each {|n| {name: $n, why: $"pulls in ($deps), which no repo has"} }
        } else { [] }

        let gone = $gone | where name in $current | uniq-by name
        if ($gone | is-empty) { break }
        $dropped = $dropped ++ $gone
        $kept = $current | where $it not-in $gone.name
        assert (($kept | length) < ($current | length)) $"packages-resolve: a round that drops ($gone.name | str join ' ') keeps every target"
    }

    let lost = $targets | where $it not-in $kept and $it not-in $dropped.name?
    assert ($lost | is-empty) $"packages-resolve: neither kept nor dropped: ($lost | str join ' ')"
    {kept: $kept, dropped: $dropped}
}

# Modules of a meta.phase role: early runs before the install pass, packages unchecked, and after it; never in config.
def phase-ids [ctx: record, phase: string]: nothing -> list<string> {
    assert ($phase in $PHASES) $"phase-ids: no phase ($phase)"
    $ctx.modules | where {|m| $m.meta.phase? == $phase and $m.cfg.enable and not $m.broken } | get id
}

# --packages-unchecked: runs even before the module's packages are installed (base/pacman, ahead of the install pass).
def module-system [ctx: record, id: string, --packages-unchecked]: nothing -> bool {
    let planned = pipeline-plan $ctx system [$id] false --packages-unchecked=$packages_unchecked
    assert ($planned | all { $in.id == $id }) $"module-system: ($planned.id? | str join ' ') planned for ($id) alone"
    let results = pipeline-apply $ctx $planned system 1
    assert (($results | length) == ($planned | length)) $"module-system: ($results | length) results for ($id)"
    pending-save $planned.id $results
    $results | all { $in.ok }
}

# Never --wrapped: nu evaluates a wrapped main's `--flag=(expr)` arguments before its body runs, as root here.
def main [] {
    error make {msg: "system-apply.nu <apply|install|config|packages|module|migrate|set|adduser|banner-clear|banner-pending-clear>"}
}

# apply <sha> <install|config|sync> [run id]: unpack repo and secrets from stdin, run the stage's steps, report in
# SYSTEM_STAGES. The asking run's id is a positional: a value-taking flag is the argv shape nu evaluates before main.
def "main apply" [sha: string, stage: string, run?: string, --unattended, --force, --yes]: nothing -> nothing {
    let run = $run | default ""
    repo-guard | ignore
    if $stage not-in ($STAGES | columns) { error make {msg: $"apply: ($stage) is none of ($STAGES | columns | str join ', ')"} }
    if $run != "" and not ($run =~ $RUN_ID) { error make {msg: $"apply: ($run) is not a run id"} }
    locked
    run-open $"system ($stage)"
    log-debug $"system ($stage) for the run ($run)" {kind: run, target: $stage, user_run: $run}
    # gone until every step ended, so an interrupted run never vouches for steps it did not run
    rm --force $SYSTEM_STAGES


    assert ($env.DOT_RUN_ID =~ $RUN_ID) $"apply: root's run id '($env.DOT_RUN_ID)' is none"
    let rows = try {
        tmp-dir-run --parent $RUN_TMP {|work|
            # the working tree, uncommitted edits included: the root prompt is the gate, not a commit
            ^tar -x --no-same-owner --no-same-permissions -C $work -f - repo.tar secrets.tar
            open --raw ($work | path join repo.tar) | system-unpack $SYSTEM_REPO $sha
            stages-run $stage ($work | path join secrets.tar) $unattended $force $yes
        }
    } catch {|e| run-journal; error make $e }

    assert ($rows | is-not-empty) $"apply: no step ran for ($stage)"
    {run: $run, root_run: $env.DOT_RUN_ID, stages: $rows} | to nuon | save-atomic $SYSTEM_STAGES
    run-journal
    exit (stages-exit $rows.code)
}

# set <target> [--default], the json value on stdin: a machine option or platform key into root's file. Not argv: nu
# refuses a bare true, false, null or -5 there before main runs.
def "main set" [target: string, --default]: nothing -> nothing {
    let repo = repo-guard
    locked
    run-open "system set"

    let ok = try {
        # read only under the lock: the re-exec hands stdin on, so the first process leaves it unread
        let value = if $default { null } else { ^cat | from json }
        let module = root-store $repo $target $value $default
        log-info $"set ($target)"

        if $module == null { true } else {
            let ctx = pipeline-load $repo system
            let own = if "system" in (module-get $ctx $module).verbs { [$module] } else { [] }
            # a reader's files hold the option too: the firewall must open the port sshd just moved to
            # all of them run before the verdict: `all` on the stream would stop at the first failure
            let passed = $own ++ (module-readers $ctx.modules $module [system]) | each {|id| module-system $ctx $id } | collect
            $passed | all { $in }
        }
    } catch {|e| run-journal; error make $e }

    run-journal
    if not $ok { exit $EXIT_FAILURES }
}

def root-file [file: any]: nothing -> path {
    if $file == null or not ($file | str starts-with $ROOT_OPTIONS_DIR) {
        error make {msg: $"set: this machine's file is ($file | default 'none'), not one of root's under ($ROOT_OPTIONS_DIR)"}
    }
    assert (".." not-in ($file | path split)) $"root-file: ($file) leaves ($ROOT_OPTIONS_DIR)"
    $file
}

# Stores target in root's file: the module whose option it is, null for a platform key.
def root-store [repo: path, target: string, value: any, default: bool]: nothing -> any {
    assert (not $default or $value == null) $"root-store: ($target) reset and set to ($value | to nuon) at once"
    let cell = platform-target $target

    if $cell != null {
        let file = root-file (platform-load $repo).file
        let update = platform-update $repo $file $cell $value
        if $update.updated != $update.text { $update.updated | save-atomic $file }
        return null
    }

    let parts = option-target-parse $target
    if $parts == null { error make {msg: $"set: ($target) names no option"} }
    let ctx = pipeline-load $repo system
    let m = module-get $ctx $parts.mod
    assert ($m.id == $parts.mod) $"root-store: ($m.id) loaded for ($target)"
    let file = root-file $ctx.platform.options_file
    let spec = option-store-check $m $parts.key $value $default $m.selected {name: "platform", file: $file}

    if $spec.scope != "machine" { error make {msg: $"set: ($target) is a user option, the profile's"} }
    options-file-set $file [$parts.mod $parts.key] $value --remove=$default

    $parts.mod
}

# every declared package from [lsck0] in one pass, base/pacman first, base/yubikey last
def "main install" [--unattended, --yes]: nothing -> nothing {
    let repo = entry-begin install $unattended
    step-guarded install $FAILURES { install-run $repo $unattended $yes }
}

def install-run [repo: path, unattended: bool, yes: bool]: nothing -> nothing {
    failures-begin $FAILURES
    # the install stage runs base/pacman's verb, so root's state is migrated before it, as config does
    migrations-run $repo system | ignore
    # --init only for a lost keyring; --populate always, as --init writes pubring.gpg first and an interrupted stage
    # would otherwise leave a keyring that never gets archlinux's keys
    if not ($PACMAN_KEYRING | path exists) { ^pacman-key --init }
    ^pacman-key --populate archlinux
    let offline = (which nm-online | is-not-empty) and not (try { ^nm-online $"--timeout=($OFFLINE_WAIT_S)"; true } catch { false })
    if $offline { log-warn $"still offline after ($OFFLINE_WAIT_S)s" }
    let ctx = pipeline-load $repo system --progress
    assert ($ctx.layer == "system") $"install-run: the ($ctx.layer) layer's modules"
    # pipeline-apply records the failure itself
    for id in (phase-ids $ctx early) { if not (module-system $ctx $id --packages-unchecked) { exit $EXIT_ABORTED } }
    # a power cut mid-transaction leaves the lock, and every retry boot would fail on it; any libalpm frontend holds it open
    if ($PACMAN_LOCK | path exists) and not (process-running pacman) and (^fuser --silent $PACMAN_LOCK | complete).exit_code != 0 {
        rm --force $PACMAN_LOCK
    }
    let declared = modules-packages $ctx.modules $ctx.platform

    # at a terminal a lab outage skips the packages now, not after DOWNLOAD_TRIES warnings; unattended waits it out
    if not $unattended and not $offline and $ctx.platform.facts.homelab? == true and (mirror-silent) {
        log-warn ($"the homelab mirror ($HOMELAB.mirror.lsck0) does not answer: packages skipped, "
            + "what needs a new one stays pending until a dot sync once it does")
        exit $EXIT_PENDING
    }

    pacman-retry "the database sync" (if $offline { $OFFLINE_TRIES } else { $DOWNLOAD_TRIES }) -Syy --noconfirm

    # one package the mirror cannot resolve drops only itself and what needs it, never the whole pass
    let probe = {|targets|
        let r = with-env {LC_ALL: C} { ^pacman -Sp --noconfirm --print-format "%n" ...$targets | complete }
        {ok: ($r.exit_code == 0), output: ($r.stdout + $r.stderr | lines)}
    }

    let resolved = packages-resolve $declared.pacman $probe
    assert ($resolved.kept | all { $in in $declared.pacman }) "install-run: would install what no module declares"

    for d in ($resolved.dropped | where why != $NOT_ON_MIRROR) {
        fail $"($d.name): ($d.why), left out of this pass; what needs it stays pending"
    }

    let built = lsck0-built
    let missing = $resolved.dropped | where why == $NOT_ON_MIRROR | get name
    # base/pacman leaves [lsck0] out while the lab does not answer: what only it carries waits, its ask times kept
    let lsck0_on = open --raw $PACMAN_CONF | lines | any {|l| ($l | str trim) == $LSCK0_SECTION }

    let absent = if $lsck0_on { mirror-awaited $missing (ledger-get $LEDGER_AWAITED) $built (date now) } else {
        {awaited: $missing, failed: [], record: (ledger-get $LEDGER_AWAITED)}
    }
    assert ($absent.failed | all { $in not-in $absent.awaited }) $"install-run: both failed and awaited: ($absent.failed | str join ' ')"

    ledger-set $LEDGER_AWAITED $absent.record
    for name in $absent.failed { fail $"($NOT_ON_MIRROR): ($name) \(no build since it was first asked for carries it: a typo, or its build failed\)" }

    if not $lsck0_on and ($absent.awaited | is-not-empty) {
        log-note $"[lsck0] left out while the homelab mirror does not answer: ($absent.awaited | str join ' ') wait for it, then dot sync"
    } else if ($absent.awaited | is-not-empty) {
        let next = "the next weekly build (Sunday) brings them, then dot sync"
        log-note $"($NOT_ON_MIRROR) yet, newer than its last build: ($absent.awaited | str join ' '); ($next)"
    }

    let available = $resolved.kept
    let wanted = packages-wanted $available

    log-info $"sources: ($available | length) packages, ($wanted | length) to install in one pass, ($resolved.dropped | length) left out"
    # -uu moves pacstrap's packages onto the snapshot and a pin back onto an older one; --ask 4 replaces old names
    let upgrade = if $unattended or ($ctx.platform.facts.lsck0_snapshot | is-not-empty) { "-Suu" } else { "-Su" }
    pacman-retry "the install pass" $DOWNLOAD_TRIES $upgrade --needed --noconfirm --ask 4 ...$wanted
    date now | format date '%+' | save --force $INSTALL_PASS_FILE

    # a machine off the lab syncs without [lsck0] (base/pacman's lsck0-drop), so it has no database to record
    if ($LSCK0_DB | path exists) {
        let synced = ls $LSCK0_DB | get 0.modified | date to-timezone UTC | format date '%FT%TZ'
        ledger-set snapshot [$"($ctx.platform.facts.lsck0_snapshot | default latest) ($synced) (open --raw $LSCK0_DB | hash sha256)"]
    }

    if ($declared.incomplete | is-not-empty) {
        fail $"ledger: not removing dropped packages, these modules declare none: ($declared.incomplete | str join ' ')"
    } else {
        try { ledger-packages $declared.pacman $ctx.platform.packages_keep $yes } catch {|e|
            fail $"ledger: removing dropped packages: (cause-text (cause-from-error $e))"
        }
    }

    if ($declared.nix | is-not-empty) and (which nix | is-not-empty) {
        try { ^systemctl enable --now nix-daemon.socket } catch {|e| fail $"nix-daemon.socket: (cause-text (cause-from-error $e))" }
        # nix ships no /nix/store and a user's first call fails on it
        if not ("/nix/store" | path exists) { ^install -d -o root -g nixbld -m 1775 /nix/store }
    }

    # again now its packages are in: config leaves base/pacman out, so what its inputs gate is planned only here
    for id in ((phase-ids $ctx early) ++ (phase-ids $ctx install)) { module-system $ctx $id | ignore }
    failures-end install
    if ($absent.awaited | is-not-empty) { exit $EXIT_PENDING }
}

# Handed secrets root deletes unread: a non-regular file (a link could point anywhere) or one nothing declares.
export def secrets-refused [handed: list<record>, allowed: list<string>]: nothing -> list<string> {
    assert ($allowed | all { $in !~ '^/|(^|/)\.\.(/|$)' }) $"secrets-refused: a name outside the secrets dir in ($allowed | str join ' ')"
    let refused = $handed | where {|f| $f.type != "file" or $f.name not-in $allowed } | get name
    assert ($handed | all { $in.type == "file" or $in.name in $refused }) "secrets-refused: a link or special file would stay"
    $refused
}

# Records which secrets this config stage was handed, so a later sync can tell unprivileged that root has the same.
def secrets-record [secrets: path]: nothing -> nothing {
    assert ($secrets | str starts-with $"($RUN_TMP)/") $"secrets-record: ($secrets) is not on the tmpfs"
    let held = files-under $secrets | path relative-to $secrets
    let group = if (group-exists $ADMIN_GROUP) { [-g $ADMIN_GROUP -m 640] } else { [-m 600] }
    ^install ...$group /dev/null $SYSTEM_SECRETS_DIGEST
    $"(secrets-digest $secrets $held)\n" | save --force --raw $SYSTEM_SECRETS_DIGEST
    let mode = ls --long $SYSTEM_SECRETS_DIGEST | get 0.mode
    assert ($mode ends-with "---") $"secrets-record: ($SYSTEM_SECRETS_DIGEST) is open to everybody: ($mode)"
}

# every system verb; the secrets arrive as a tar on stdin into a tmpfs gone at exit
def "main config" [--unattended, --force]: nothing -> nothing {
    let repo = entry-begin config $unattended
    step-guarded config $FAILURES { config-run $repo $force }
}

def config-run [repo: path, force: bool]: nothing -> nothing {
    failures-begin $FAILURES
    # a pending migration converts root's state before any verb reads it, also without a sync
    migrations-run $repo system | ignore
    let ctx = pipeline-load $repo system --progress
    assert ($ctx.layer == "system") $"config-run: the ($ctx.layer) layer's modules"

    let run = tmp-dir-run --parent $RUN_TMP {|secrets|
        ^tar -x --no-same-owner --no-same-permissions -C $secrets -f -
        let allowed = system-secrets $repo $ctx.platform.facts.wireguard?

        let handed = files-under $secrets --every-kind | each {|f| {name: ($f | path relative-to $secrets), type: ($f | path type)} }

        secrets-refused $handed $allowed | each { rm --force ($secrets | path join $in) } | ignore
        let left = files-under $secrets --every-kind | path relative-to $secrets
        assert ($left | all { $in in $allowed }) $"config-run: a secret nothing declares stays in ($secrets)"
        secrets-record $secrets
        $env.DOTFILES_SECRETS = $secrets
        let early = phase-ids $ctx early
        let planned = pipeline-plan $ctx system [] $force --progress | where id not-in $early
        let results = pipeline-apply $ctx $planned system 1

        # the install stage holds the early modules' lines
        pending-save $planned.id $results --full --keep $early
        {results: $results, waiting: ($results | any { $in.pending? != null })}
    }

    adduser-wrapper $NU_ROOT ($SYSTEM_REPO | path join $ENTRY) | save-atomic $ADDUSER_BIN --mode 755
    try { ledger-units $repo ($ctx.modules | where cfg.enable) system | ignore } catch {|e|
        fail $"ledger: disabling dropped units: (cause-text (cause-from-error $e))"
    }
    # last, so every initramfs and cmdline change of this run is rebuilt once, then signed and verified
    for b in (barriers-run $ctx $force | where not ok) { fail $"barrier of ($b.id): ($b.error)" }
    failures-end config
    if $run.waiting { exit $EXIT_PENDING }
}

# remove explicit packages no module declares, after a yes
def "main packages" [--yes, --unattended]: nothing -> nothing {
    let repo = entry-begin packages $unattended
    step-guarded packages $FAILURES { packages-run $repo $yes }
}

def packages-run [repo: path, yes: bool]: nothing -> nothing {
    let ctx = pipeline-load $repo system
    assert ($ctx.layer == "system") $"packages-run: the ($ctx.layer) layer's modules"
    let declared = modules-packages $ctx.modules $ctx.platform

    if ($declared.incomplete | is-not-empty) {
        error make {msg: $"not removing anything, these modules declare no packages right now: ($declared.incomplete | str join ' ')"}
    }

    let found = packages-convergence $declared.pacman $ctx.platform.packages_keep
    if ($found.remove | is-empty) { return }
    assert ($found.remove | all { $in not-in $declared.pacman }) $"packages-run: would remove a declared one of ($found.remove | str join ' ')"
    assert ($found.remove | all { $in not-in $ctx.platform.packages_keep }) $"packages-run: would remove a kept one of ($found.remove | str join ' ')"
    print $"not declared by any module: ($found.remove | str join ' ')"
    if not ($yes or (tty-confirm $"remove these ($found.remove | length)?")) { return }
    let kept = packages-orphans-remove $found.resolved $found.remove
    if ($kept | is-not-empty) { log-info $"still needed by another package, kept as a dependency: ($kept | str join ' ')" }
}

# module <id>: that module's system verb alone, for running it by hand; the system verb is the only one root runs
def "main module" [id: string]: nothing -> nothing {
    let repo = entry-begin module
    let ctx = pipeline-load $repo system
    if "system" not-in (module-get $ctx $id).native { error make {msg: $"($id) has no native system verb"} }
    if not (module-system $ctx $id) { exit $EXIT_FAILURES }
}

def "main migrate" [--baseline]: nothing -> nothing {
    let repo = entry-begin migrate
    migrations-run $repo system --baseline=$baseline | ignore
}

# banner-clear: drop a failed config stage's login banner; an entry, not a bare rm, so polkit's kept approval covers it
def "main banner-clear" []: nothing -> nothing {
    repo-guard | ignore
    assert ($CONFIG_ISSUE | str starts-with "/etc/issue.d/") $"banner-clear: ($CONFIG_ISSUE) is no login banner"
    rm --force $CONFIG_ISSUE
}

# banner-pending-clear: drop the login banner of an install chain that ended waiting on the network
def "main banner-pending-clear" []: nothing -> nothing {
    repo-guard | ignore
    assert ($PENDING_ISSUE | str starts-with "/etc/issue.d/") $"banner-pending-clear: ($PENDING_ISSUE) is no login banner"
    rm --force $PENDING_ISSUE
}

# adduser-dotfiles <name> [--profile <p>]: sh turns the flag into the entry's positional, so nu never parses its value
export def adduser-wrapper [nu_bin: path, entry: path]: nothing -> string {
    # sh takes each as one word, unquoted
    assert ($nu_bin =~ '^/[\w./-]+$') $"adduser-wrapper: ($nu_bin) is no absolute path of one word"
    assert ($entry =~ '^/[\w./-]+$') $"adduser-wrapper: ($entry) is no absolute path of one word"
    let script = $ADDUSER_WRAPPER | str replace --all "@NU@" $nu_bin | str replace --all "@ENTRY@" $entry
    assert ($script !~ '@[A-Z]+@') "adduser-wrapper: a placeholder is left"
    assert ($script | str starts-with "#!/bin/sh\n") "adduser-wrapper: the kernel runs no script without its first line"
    $script
}

# adduser <name> [profile]: a non-wheel login with its own checkout; rerun-safe.
def "main adduser" [name: string, profile?: string]: nothing -> nothing {
    let repo = repo-guard
    if not ($name =~ $USERNAME_PATTERN) { error make {msg: $"invalid name '($name)', expected ($USERNAME_PATTERN)"} }
    let profiles = profile-names $repo | append $PROFILE_CUSTOM

    let picked = if $profile != null { $profile } else if (is-terminal --stdin) {
        print --stderr $"profiles: ($profiles | str join ' ')"
        input $"profile for ($name) [($PROFILE_CUSTOM)]: " | default --empty $PROFILE_CUSTOM
    } else { $PROFILE_CUSTOM }

    if $picked not-in $profiles { error make {msg: $"unknown profile '($picked)', one of: ($profiles | str join ' ')"} }
    let existing = ^id -u $name | complete

    if $existing.exit_code == 0 and ($existing.stdout | str trim | into int) < $LOGIN_UID_MIN {
        error make {msg: $"($name) is a system account, not a login to add"}
    }

    if $existing.exit_code != 0 { ^useradd -m --skel $EMPTY_SKEL -s /usr/bin/zsh $name }
    if (^passwd -S $name | split row " " | get 1) != "P" { ^passwd $name }
    let home = ^getent passwd $name | split row ":" | get 5
    assert ($home =~ '^/[^/]') $"adduser: ($name) has the home '($home)'"
    assert ($home != $ROOT_HOME) $"adduser: ($name) shares root's home"
    let checkout = $home | path join projects arch-dotfiles

    if not ($checkout | path join .git | path exists) {
        let dotfiles_url = bootstrap-const $repo DOTFILES_URL
        let key_file = bootstrap-const $repo SIGNING_KEY_FILE
        let fingerprint = bootstrap-const $repo SIGNING_KEY_FINGERPRINT $FINGERPRINT_VALUE

        ^runuser -u $name -- git clone --filter=blob:none $dotfiles_url $checkout
        let signer = signature-signer ($repo | path join $key_file) [git -C $checkout verify-commit --raw HEAD] --as $name

        if $signer != $fingerprint {
            # as the login: its home's paths are its own, a swapped-in symlink would aim root's delete elsewhere
            ^runuser -u $name -- rm --recursive --force $checkout
            error make {msg: $"($dotfiles_url) HEAD is not signed by ($fingerprint), refusing it"}
        }
    }

    let live = $home | path join .config dotfiles profile.nuon

    # from root's copy, written as the login: its checkout and home are its own to swap a path in
    if $picked != $PROFILE_CUSTOM and not ($live | path exists) {
        profile-copy $repo $picked | ^runuser -u $name -- install -Dm644 /dev/stdin $live
    }

    # root's copy: the login can write its own checkout
    profile-owner-grant $name (profile-file-capabilities (profile-file $repo $picked))
    (^systemd-run --quiet --wait --pipe --collect $"--uid=($name)" -p PAMName=login -p $"WorkingDirectory=($checkout)"
        nu --no-config-file scripts/dot.nu apply --packages --user)
}
