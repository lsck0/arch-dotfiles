# The health checks of `dot status`.

use std/assert
use proc.nu [succeeds]
use state.nu [dir-create SYSTEM_REPO SYSTEM_STATE state-dir xdg file-trim save-atomic unit-active HOOK_WATCH_PREFIX HOOK_RUN_PREFIX]
use ledger.nu [ledger-get mirror-awaits]
use platform.nu [platform-load]
use profile.nu [profile-has]
use secrets.nu [secret-is-plaintext OWNER_WITNESS]
use system.nu [system-files system-roots root-acts-on system-recorded secrets-digest SECRETS_PREFIX SECRETS_DIGEST]
use preserve.nu [preserve-report]
use pipeline.nu [pipeline-load pending-recorded]
use online.nu [offline-escape]
use modules.nu [modules-packages modules-discover]
use cause.nu [failures-group names-shown]
use invariants.nu [invariants-load]
use cli.nu [crash-file crash-list crash-read]
use usage.nu [counted]
use ../../configs/base/yubikey/scripts/audit.nu [audit-findings]
use ../../configs/core/alloy/scripts/desktop-metrics.nu [crashes-own journal-text COREDUMP_FIELDS COREDUMP_MESSAGE]
use ../../configs/base/xdg/scripts/reclaim.nu [reclaim-conflicts reclaim-target]

# the boot chain barrier's record (base/boot/systemd-boot's meta.barrier): when it last went through
export const BOOT_BARRIER = "modules/base/boot/systemd-boot/barrier.nuon"
const REPO = path self ../..
const PROFILES_CONF = path self ../../configs/base/apparmor/config/profiles.conf
const LUKS_TOKENS = [TPM2 FIDO2]
# core/veracrypt's container (veracrypt-vault.nu), and that module's user record: it is applied here
const VAULT_CONTAINER = [sync vault.hc]
export const VAULT_MODULE_RECORD = [modules core veracrypt link.nuon]
# base/xdg's user record: its reclaims are moved only where it is applied
export const XDG_MODULE_RECORD = [modules base xdg link.nuon]
# a sha256sum line: 64 hex digits, two separator chars, the path
const SHA256SUM_PATH_AT = 66
const LUKS_ROOT = 'rd\.luks\.(?:name|uuid)=(?<uuid>[0-9a-fA-F-]+)'
const LUKS_TOKEN_MISSING = 'No valid (?<token>TPM2|FIDO2) token data found'
# systemd's lines for a user-hook oneshot ending, as module.nu's user-hook describes it
const HOOK_OUTCOME = ['^(Failed to start|Finished) ' $HOOK_RUN_PREFIX ' .* hook\.$'] | str join
const WITNESS = $REPO | path join $OWNER_WITNESS
const APPARMOR_MANUAL = "/etc/apparmor/flags.d/manual.conf"
const PRESERVED_PREFIX = "preserved: "
# the units the firewall check asks for by name (base/nftables)
export const FIREWALL_UNITS = {inbound: [fw-lockdown.service fw-inbound.service], egress: fw-egress.service}
const SNAPSHOT_MAX_DAYS = 30
# what stuck reads changes only with a database sync or an install: its rows are cached on these stats
const PACMAN_DBS = ["/var/lib/pacman/local" "/var/lib/pacman/sync"]
const STUCK_CACHE = "dotfiles/doctor-stuck.msgpackz"
# `pacman -Sl` marks a package whose installed version differs from that repo's
const SL_DIFFERS = '^(?<repo>\S+) (?<name>\S+) (?<version>\S+) \[installed: (?<installed>[^\]]+)\]$'
# how far back `dot status` looks for programs that dumped core
const CORES_SINCE = "-24h"
# a nix store path: /nix/store/<32-char hash>-<package>/...
const NIX_STORE_EXE = '^/nix/store/[0-9a-z]{32}-(?<package>[^/]+)/'
const SHOWN_MAX = 8
# failure groups dot status shows per FAILURES file, one line each
const GROUPS_SHOWN = 5
# an invariant probe's answer while the module behind it waits on its packages
const INVARIANT_PENDING = "pending"
# pending work, no fault: `dot status` prints it under this word; --brief, --json and the exit code count it as FAIL
const TODO = "todo"
# `dot status` lists the checks in this order: what needs action first
const LEVELS = [FAIL $TODO note ok]
# a systemd-run without --unit (run-u<n>, run-p<pid>-i<n>): its caller has the exit status, failure-notify skips it too
const UNIT_AD_HOC = '^run-(u[0-9]+|p[0-9]+-i[0-9]+)\.'

def report [level: string, check: string, text: string]: nothing -> record {
    assert ($level in $LEVELS) $"report ($check): doctor-lines prints no level ($level)"
    assert ($check =~ '^[a-z]+$') $"report: --brief's readers cut '($check)' at the first colon"
    assert ($text != "") $"report ($check): a ($level) that says nothing"
    {level: $level, check: $check, text: $text}
}

# Per FAILURES file: a head line with its count and where the detail is, then one line per failure group.
export def failures-reports [files: list<path>]: nothing -> list<record> {
    assert equal ($files | uniq) $files $"failures-reports: a file read twice shows its failures twice: ($files | str join ' ')"
    if ($files | is-empty) { return [(report ok failures "no FAILURES.* left by dot apply")] }
    let reports = $files | each {|f|
        let entries = open --raw $f | lines | where ($it | str trim) != "" | each { str replace --all $"($REPO)/" "" }
        let groups = failures-group $entries
        assert (($entries | is-empty) == ($groups | is-empty)) $"failures-reports: ($entries | length) lines of ($f) in ($groups | length) groups"
        let more = if ($groups | length) > $GROUPS_SHOWN { [$"  +(($groups | length) - $GROUPS_SHOWN) more in ($f | path basename)"] } else { [] }
        let from = $"($f | path basename) from (ls $f | get 0.modified | format date '%F %H:%M')"

        [$"($from), ($entries | length) failed; the detail: dot log --trace"] ++ ($groups | first $GROUPS_SHOWN | each { $"  ($in)" }) ++ $more
        | each { report FAIL failures $in }
    } | flatten
    assert (($reports | length) >= ($files | length)) $"failures-reports: a file without its head line among ($files | str join ' ')"
    $reports
}

def failures []: nothing -> list<record> {
    assert ($REPO | path join scripts dot.nu | path exists) $"failures: ($REPO) is no checkout, a FAILURES file elsewhere stays unseen"
    failures-reports (glob ($REPO | path join "FAILURES.*") | where { (ls $in | get 0.size) > 0B })
}

def hashes [dir: path, files: list<string>]: nothing -> list<string> {
    assert ($files | all { not ($in starts-with "/") }) $"hashes ($dir): an absolute path compares with nothing: ($files | first 3)"
    assert ("" not-in $files) $"hashes ($dir): a file without a name"
    if ($files | is-empty) { return [] }
    cd $dir
    let summed = $files | str join "\u{0}" | ^xargs -0 sha256sum | complete
    # an unreadable file would otherwise drop out and count as differing
    if $summed.exit_code != 0 { error make {msg: $"($dir): ($summed.stderr | lines | first 3 | str join '; ')"} }

    let sums = $summed.stdout | lines
    assert equal ($sums | length) ($files | length) $"hashes ($dir): a file without a sum counts as differing"
    assert ($sums | all { ($in | str length) > $SHA256SUM_PATH_AT }) $"hashes ($dir): a sum without its path"
    $sums
}

def config-pending []: nothing -> list<record> {
    if not ($SYSTEM_REPO | path exists) { return [] }
    let head = ^git -C $REPO rev-parse HEAD | str trim
    assert ($head =~ '^[0-9a-f]{40}$') $"config-pending: ($REPO) is at no commit: ($head)"
    let source = file-trim ($SYSTEM_REPO | path join .source)
    let roots = system-roots $REPO
    let ours = system-files $REPO "--cached" --roots $roots | append (system-files $REPO "--others" --roots $roots) | uniq
    assert ($ours | is-not-empty) $"config-pending: root's copy of ($REPO) would hold no file"
    let private = $ours | where ($it | str starts-with $SECRETS_PREFIX)
    let skip = $"./($SECRETS_PREFIX | str trim --right --char '/')"
    let theirs = cd $SYSTEM_REPO | ^find . -path $skip -prune -o -type f ! -name .source ! -name $SECRETS_DIGEST -printf '%P\n' | lines
    let both = try { {a: (hashes $REPO ($ours | where $it not-in $private)), b: (hashes $SYSTEM_REPO $theirs)} } catch {|e| {error: $e.msg} }

    if $both.error? != null { return [(report FAIL config $"cannot compare the root copy with the checkout: ($both.error)")] }
    let paths = ($both.a | where $it not-in $both.b) ++ ($both.b | where $it not-in $both.a) | each { str substring $SHA256SUM_PATH_AT.. } | uniq
    assert ($paths | all { $in in $ours or $in in $theirs }) $"config-pending: no file, so the sums' path column moved: ($paths | first 3)"
    assert ($paths | all { not ($in | str starts-with $SECRETS_PREFIX) }) "config-pending: compares a secret as a plain file, its digest does that"
    # only what root acts on makes an apply due; a user-only module's file rides along with the next root entry
    let acted = try { root-acts-on $REPO (system-recorded) $paths | length } catch { $paths | length }
    assert ($acted <= ($paths | length)) $"config-pending: root acts on ($acted) of ($paths | length) differing files"
    let digest = file-trim ($SYSTEM_REPO | path join $SECRETS_DIGEST)

    let differing = [
        (if $acted > 0 { counted $acted file })
        (if (secrets-digest $REPO $private) != $digest { $SECRETS_PREFIX })
    ] | compact

    let waiting = ($paths | length) - $acted

    if ($differing | is-not-empty) {
        let at = $"the root copy is at ($source | str substring 0..6), the checkout at ($head | str substring 0..6)"
        [(report $TODO config $"dot apply pending: ($at) with ($differing | str join ' and ') differing")]
    } else if $waiting > 0 {
        [(report ok config $"the root copy matches the checkout in what root acts on; (counted $waiting 'user-only file') left for its next entry")]
    } else {
        [(report ok config "the root copy matches the checkout")]
    }
}

def reboot []: nothing -> list<record> {
    assert (not ($BOOT_BARRIER | str starts-with "/")) $"reboot: ($BOOT_BARRIER) leaves root's state"
    let built = try { open ($SYSTEM_STATE | path join $BOOT_BARRIER) | get built | into datetime } catch { null }
    if $built == null { return [] }
    let boot = open /proc/stat | lines | parse "btime {s}" | get 0.s | into int | $in * 1_000_000_000 | into datetime
    assert ($boot <= (date now)) $"reboot: btime read as ($boot), nanoseconds of another unit"

    if $built > $boot {
        let built = $built | format date '%F %H:%M'
        [(report $TODO reboot $"reboot pending: the boot chain was rebuilt ($built), after this boot")]
    } else {
        [(report ok reboot "the running boot chain is the latest built")]
    }
}

def invariants []: nothing -> list<record> {
    let live = invariants-load | where where == live
    assert ($live | is-not-empty) "invariants: none is checked on a running machine"
    assert ($live | all { $in.probe != "" }) $"invariants: a row without a probe reads as empty: ($live | where probe == '' | get key)"
    assert ($INVARIANT_PENDING not-in $live.want) $"invariants: a row wants ($INVARIANT_PENDING), the word for not checked yet"
    assert equal ($live.key | uniq) $live.key $"invariants: one key for two rows: ($live.key | uniq --repeated | str join ' ')"
    $live | each {|i|
        let value = do { ^bash -c $i.probe } | complete | get stdout | str trim
        if $value == "n/a" { return null }

        if $value == $INVARIANT_PENDING {
            report note invariant $"($i.key) pending: its module waits on its packages, see the pending check"
        } else if $value == $i.want {
            report ok invariant $"($i.key)=($value)"
        } else {
            report FAIL invariant $"($i.key)=($value), expected ($i.want)"
        }
    } | compact
}

# Modules the last run left waiting (packages, network, a dependency), plus the way through when no name resolves.
export def pending-reports [lines: list<string>]: nothing -> list<record> {
    assert ($lines | all { ($in | str trim) != "" }) $"pending-reports: a blank line for a waiting module: ($lines | to nuon)"
    if ($lines | is-empty) { return [(report ok pending "no module waits on its packages, the network or a dependency")] }
    let way = offline-escape $lines --portal

    if $way != null { assert ($way.why != "") $"pending-reports: a way through with no reason: ($way | to nuon)" }
    let escape = if $way == null { [] } else {
        [(report note pending (if $way.command == null { $way.why } else { $"($way.why) ($way.command) && dot apply" }))]
    }

    ($lines | each { report note pending $in }) ++ $escape
}

def apparmor []: nothing -> list<record> {
    if (file-trim /sys/module/apparmor/parameters/enabled) != "Y" {
        return [(report FAIL apparmor "apparmor is not enabled in the kernel")]
    }

    let rows = {|file|
        open --raw $file | lines | where not ($it | str starts-with "#") | parse --regex '^(?<name>\S+)\s+(?<mode>\S+)'
    }

    let baseline = do $rows $PROFILES_CONF
    assert equal ($baseline.name | uniq) $baseline.name $"apparmor: two modes for ($baseline.name | uniq --repeated | str join ' ')"
    assert ($baseline.mode | all { $in =~ '^(enforce|complain)(,|$)' }) $"apparmor: ($PROFILES_CONF) names a mode of another kind"
    let enforced = $baseline | where ($it.mode | str starts-with enforce) | get name
    assert ($enforced | is-not-empty) $"apparmor: ($PROFILES_CONF) enforces nothing, so nothing could be backed off"
    assert ($enforced | all { not ($in | str contains "/") }) $"apparmor: a path in ($PROFILES_CONF) matches no profile name: ($enforced | to nuon)"

    let backed = if ($APPARMOR_MANUAL | path exists) { do $rows $APPARMOR_MANUAL } else { [] }
        | where {|r| not ($r.mode | str starts-with enforce) and $r.name in $enforced }
        | each { $"($in.name):($in.mode)" }

    let live = glob /proc/[0-9]*/attr/apparmor/current | each {|f| file-trim $f }
        | where ($it | str ends-with " (complain)") | each { str replace " (complain)" "" } | uniq | sort
        | where $it in $enforced | each { $"($in):complain \(running\)" }

    let disabled = if ("/etc/apparmor.d/disable" | path exists) {
        # a link aa-install made to disable the stock stub of a profile apparmor.d or this repo replaces is no back-off
        ls /etc/apparmor.d/disable | get name | path basename | where $it in $enforced
            | where {|n| [$"($n).apparmor.d" $"($n).dotfiles"] | all {|f| not ("/etc/apparmor.d" | path join $f | path exists) } }
            | each { $"($in):disabled" }
    } else { [] }

    if ($backed ++ $live ++ $disabled | is-not-empty) {
        [(report FAIL apparmor $"backed off from enforce: (names-shown ($backed ++ $live ++ $disabled) $SHOWN_MAX); aa enforce <profile>")]
    } else {
        [(report ok apparmor "every profiles.conf profile is in its baseline mode")]
    }
}

def snapshot []: nothing -> list<record> {
    let rows = with-env {DOT_LAYER: system} { ledger-get snapshot }
    assert (($rows | length) <= 1) $"snapshot: the ledger holds more than the last one: ($rows | str join ', ')"
    let entry = $rows | get --optional 0 | default "" | split row " "

    if ($entry | length) < 2 {
        return [(report note snapshot "no lsck0 snapshot in the machine ledger yet (dot apply --packages)")]
    }

    assert ($entry.0 != "") $"snapshot: a ledger row with no snapshot name: ($entry | str join ' ')"
    let pin = $entry.0
    let day = $entry.1 | split row T | first
    assert ($day =~ '^\d{4}-\d{2}-\d{2}$') $"snapshot: the ledger's row ends in no date: ($entry | str join ' ')"
    let age = (date now) - ($entry.1 | into datetime) | $in / 1day | math floor
    let stale = $age > $SNAPSHOT_MAX_DAYS

    [(report (if $stale { "FAIL" } else { "ok" }) snapshot $"lsck0 snapshot ($pin) from ($day), ($age) days old(if $stale { ': dot sync' })")]
}

# A missing name asked for after the mirror's last build only awaits its next one, so a note; others are pending.
export def packages-reports [missing: list<string>, awaits: list<string>]: nothing -> list<record> {
    assert equal ($missing | uniq) $missing "packages-reports: a package missing twice"
    assert ("" not-in $missing) "packages-reports: a missing package without a name"
    if ($missing | is-empty) { return [(report ok packages "every declared package installed")] }
    let awaited = $awaits | where $it in $missing
    let pending = $missing | where $it not-in $awaited
    assert equal (($pending | length) + ($awaited | length)) ($missing | length) $"packages-reports: a missing package is neither pending nor awaited"

    [
        (if ($pending | is-not-empty) {
            report $TODO packages $"dot apply --packages pending, declared but not installed: (names-shown $pending $SHOWN_MAX)"
        })
        (if ($awaited | is-not-empty) {
            report note packages $"not on the mirror yet, its next build brings them, then dot sync: (names-shown $awaited $SHOWN_MAX)"
        })
    ] | compact
}

# rows: packages installed above the repo's version, which -Su never replaces, so they miss every fix the repo ships.
export def stuck-reports [rows: list<record>]: nothing -> list<record> {
    assert ($rows | all { $in.installed != $in.version }) $"stuck-reports: a package at its repo's version: ($rows | to nuon)"
    assert equal ($rows.name? | default [] | uniq | length) ($rows | length) "stuck-reports: a package listed for two repos"
    assert ($rows | all { $in.repo != "" }) $"stuck-reports: a package no repo carries is not stuck: ($rows | to nuon)"
    if ($rows | is-empty) { return [(report ok stuck "no installed package sorts above its repo's version")] }
    let shown = $rows | each { $"($in.name) ($in.installed) > ($in.repo) ($in.version)" }
    [(report note stuck $"installed above the repo, -Su never replaces them: (names-shown $shown $SHOWN_MAX); sudo pacman -S <name>")]
}

# listing: `pacman -Sl`; installed packages no repo carries at their version (a repo that does lists it unmarked).
export def stuck-candidates [listing: string]: nothing -> list<record> {
    let rows = $listing | lines
    let matching = $rows | where $it =~ ' \[installed\]$' | each { split row " " | get 1 }
    let found = $rows | parse --regex $SL_DIFFERS | where name not-in $matching
    assert ($found | all { $in.installed != $in.version }) $"stuck-candidates: pacman marks an equal version as differing: ($found | to nuon)"
    $found
}

def stuck []: nothing -> list<record> {
    if (which pacman | is-empty) { return [] }
    # pacman -Sl alone took 300 ms of every status
    let dbs = $PACMAN_DBS ++ (glob /var/lib/pacman/sync/*.db)
    let key = ^stat --format "%n %s %.9Y" ...$dbs | complete | get stdout | hash sha256
    assert ($key != "") "stuck: an empty key takes a missing cache for a fresh one"
    let cache = xdg cache $STUCK_CACHE
    let cached = try { open $cache } catch { {key: ""} }

    if $cached.key == $key { return (stuck-reports $cached.rows) }
    let candidates = stuck-candidates (with-env {LC_ALL: C} { ^pacman -Sl | complete } | get stdout)
    let newer = $candidates | where {|r| (^vercmp $r.installed $r.version | into int) > 0 }
    # stuck only when it sorts above every repo that carries it
    let names = $newer | get name | uniq | where {|n| ($candidates | where name == $n | length) == ($newer | where name == $n | length) }
    let rows = $newer | where name in $names | uniq-by name
    assert equal ($rows | length) ($names | length) $"stuck: ($rows | length) rows for ($names | str join ' ')"

    # an unwritable cache costs the next status only its speed
    try { dir-create ($cache | path dirname); {key: $key, rows: $rows} | to msgpackz | save-atomic $cache }
    stuck-reports $rows
}

# dumps: the crashes to show ({exe}); one line per program, most crashes first.
export def cores-reports [dumps: list<record>]: nothing -> list<record> {
    if ($dumps | is-empty) { return [(report ok cores "no installed program dumped core in the last day")] }
    let programs = $dumps | group-by exe | items {|exe, runs|
        # a nix store program goes by its package too: graphviz-15.1.1/dot, not this dot
        let store = $exe | parse --regex $NIX_STORE_EXE | get --optional 0
        {exe: ([$store.package? ($exe | path basename)] | compact | str join "/"), count: ($runs | length)}
    }
    assert ($programs | all { $in.exe != "" }) $"cores-reports: a program without a name: ($programs | to nuon)"
    assert equal ($programs | get count | math sum) ($dumps | length) "cores-reports: a dump counts for no program"
    let shown = $programs
        | sort-by count --reverse | each { $"($in.exe) x($in.count)" }
    [(report note cores $"dumped core in the last day: (names-shown $shown $SHOWN_MAX); coredumpctl info <exe>")]
}

# The filter is the metrics' own: a project's test run that crashes on purpose is no finding about this machine.
def cores []: nothing -> list<record> {
    if (which coredumpctl | is-empty) { return [] }
    let out = ^journalctl $COREDUMP_MESSAGE --since $CORES_SINCE -o json $COREDUMP_FIELDS --no-pager | complete
    if $out.exit_code != 0 and ($out.stderr | str trim) != "" {
        return [(report note cores $"journalctl failed: ($out.stderr | str trim | lines | first)")]
    }
    # no dump in the window leaves stdout empty; a dump landing mid-listing can cut the json short
    if ($out.stdout | str trim | is-empty) { return (cores-reports []) }
    let dumps = try { $out.stdout | lines | each { from json } } catch { null }
    if $dumps == null { return [(report note cores "the crash records did not parse; coredumpctl list")] }
    cores-reports ($dumps | crashes-own | each {|d| {exe: (journal-text $d.COREDUMP_EXE)} })
}

# A package group counts as installed. ctx: the system layer as the caller loaded it, null to load it here.
def packages [ctx: any]: nothing -> list<record> {
    if $ctx != null { assert ($ctx.modules | is-not-empty) "packages: the caller's system layer holds no module" }
    if (which pacman | is-empty) { return [] }

    # every module stays in the context; --only spares the detect hooks no packages hook reads
    let ctx = if $ctx != null { $ctx } else {
        let hooked = modules-discover $REPO (platform-load $REPO).groups | where {|m| "packages" in $m.native } | get id
        pipeline-load $REPO system --only $hooked
    }

    # profile-owner in a packages hook answers from the owners file only under the system layer
    let declared = with-env {DOT_LAYER: system} { modules-packages $ctx.modules $ctx.platform } | get pacman

    assert ("" not-in $declared) "packages: a package without a name is missing for ever"
    # without a name pacman -Qq lists every installed package
    let answer = if ($declared | is-empty) { "" } else { with-env {LC_ALL: C} { ^pacman -Qq ...$declared | complete } | get stderr }
    let unmet = $answer | lines | parse "error: package '{name}' was not found" | get name

    # one query for every unmet name that may be a group: -Qg lists "<group> <member>" for those installed
    let groups = if ($unmet | is-empty) { [] } else { ^pacman -Qg ...$unmet | complete | get stdout | lines | each { split row " " | first } | uniq }
    assert ($groups | all { $in in $unmet }) $"packages: a group nobody asked for: ($groups | str join ' ')"
    packages-reports ($unmet | where $it not-in $groups) (mirror-awaits)
}

# An upgrade's new default beside a config file it found changed: pacman never merges one, and .pacsave outlives removal.
def pacnew []: nothing -> list<record> {
    if (which pacman | is-empty) { return [] }
    let found = ^find /etc "(" -name "*.pacnew" -o -name "*.pacsave" ")" -print | complete | get stdout | lines
    if ($found | is-empty) { return [(report ok pacnew "no .pacnew or .pacsave left in /etc")] }
    [(report note pacnew $"merge into the live file, then delete: (names-shown $found $SHOWN_MAX)")]
}

def firewall []: nothing -> list<record> {
    assert ($FIREWALL_UNITS.inbound | is-not-empty) "firewall: systemctl is-active without a unit says nothing of the inbound table"
    assert ($FIREWALL_UNITS.egress not-in $FIREWALL_UNITS.inbound) "firewall: the egress unit alone would pass for an inbound table"
    assert ([$FIREWALL_UNITS.egress] ++ $FIREWALL_UNITS.inbound | all { str ends-with ".service" }) "firewall: a unit without its suffix"
    if (which nft | is-empty) or (platform-load $REPO).form_factor == "wsl" { return [] }
    let egress_enabled = succeeds systemctl -q is-enabled $FIREWALL_UNITS.egress
    let egress_down = $egress_enabled and not (unit-active $FIREWALL_UNITS.egress)

    if not (succeeds systemctl -q is-active ...$FIREWALL_UNITS.inbound) {
        [(report FAIL firewall "no inbound table loaded, fw-lockdown and fw-inbound are both inactive")]
    } else if $egress_down {
        [(report FAIL firewall "fw-egress is enabled but not active")]
    } else {
        [(report ok firewall "inbound and egress tables loaded")]
    }
}

# units: names as systemctl lists them, suffix included.
export def units-owned []: list<string> -> list<string> {
    let units = $in
    assert ($units | all { $in =~ '\.[a-z]+$' }) $"units-owned: a column that is no unit: ($units | str join ' ')"
    $units | where $it !~ $UNIT_AD_HOC
}

def units []: nothing -> list<record> {
    [system user] | each {|scope|
        let failed = ^systemctl $"--($scope)" list-units --failed --plain --no-legend | lines
            | each { split row " " | first } | units-owned

        let journal = if $scope == "user" { "journalctl --user -xeu <unit>" } else { "journalctl -xeu <unit>" }

        if ($failed | is-not-empty) {
            report FAIL units $"failed ($scope) units: (names-shown $failed $SHOWN_MAX); ($journal)"
        } else {
            report ok units $"no failed ($scope) unit"
        }
    }
}

# A user-hook whose last run failed, by journal: its unit's failed state ends with the boot, the journal's does not.
def hooks []: nothing -> list<record> {
    assert ($HOOK_WATCH_PREFIX != $HOOK_RUN_PREFIX) "hooks: a watch starting would read as its hook's run"
    let dir = xdg config systemd user

    let names = glob ($dir | path join "*.path") | where { open --raw $in | str contains $"Description=($HOOK_WATCH_PREFIX) " }
        | each { path parse | get stem }

    if ($names | is-empty) { return [] }
    let units = $names | each { [-u $"($in).service"] } | flatten

    let failed = ^journalctl --user --quiet --output json --output-fields USER_UNIT,MESSAGE ...$units --grep $HOOK_OUTCOME
        | complete | get stdout | lines | each { from json }
        | group-by USER_UNIT | items {|unit, runs| {unit: $unit, ok: ($runs | last | get MESSAGE | str starts-with "Finished")} }
        | where not ok | get unit

    assert ($failed | all { ($in | path parse).stem in $names }) $"hooks: the journal answered for another unit: ($failed | str join ' ')"
    if ($failed | is-empty) { return [(report ok hooks "every user hook's last run succeeded")] }
    [(report FAIL hooks $"last run failed: (names-shown $failed $SHOWN_MAX); journalctl --user -u <unit>, then systemctl --user start <unit>")]
}

# A LUKS root whose rd.luks.options asks for no token unlocks by passphrase alone: a note with the enrol command.
export def luks-reports [cmdline: string, missing: list<string>]: nothing -> list<record> {
    assert ($missing | all { $in in $LUKS_TOKENS }) $"luks-reports: no token of ($LUKS_TOKENS | str join ' ') in ($missing | str join ' ')"
    assert ($cmdline != "") "luks-reports: an empty kernel command line says nothing of the root"
    let root = $cmdline | parse --regex $LUKS_ROOT | get --optional 0.uuid
    let options = $cmdline | parse --regex 'rd\.luks\.options=(?<o>\S+)' | get --optional 0.o | default "" | split row ","
    let asked = $LUKS_TOKENS | where {|t| $"($t | str lowercase)-device=auto" in $options }

    if $root != null and ($asked | is-empty) {
        return [(report note luks ($"the LUKS root unlocks by passphrase alone, no ($LUKS_TOKENS | str join ' or ') token enrolled: "
            + $"sudo systemd-cryptenroll --fido2-device=auto /dev/disk/by-uuid/($root) \(a touch\), or the TPM2 pin form "
            + "the system apply of base/boot/luks notes, then dot apply --system"))]
    }

    $missing | where $it in $asked | each {|t|
        report note luks ($"the LUKS root has no ($t) token, rd.luks.options asks for one: "
            + "the system apply of base/boot/luks notes the systemd-cryptenroll command")
    }
}

def luks []: nothing -> list<record> {
    assert ($LUKS_TOKENS | all {|t| $LUKS_TOKEN_MISSING | str contains $t }) "luks: the journal is never asked for one of the tokens"
    let cmdline = open --raw /proc/cmdline

    let missing = if ($cmdline | str contains "-device=auto") {
        ^journalctl --boot --quiet --identifier systemd-cryptsetup --output cat --grep $LUKS_TOKEN_MISSING
        | complete | get stdout | parse --regex $LUKS_TOKEN_MISSING | get token | uniq
    } else { [] }

    luks-reports $cmdline $missing
}

# A crash record is retired by its command's next run that goes through (cli.nu guarded): one still there is unresolved.
export def crash-reports [files: list<path>]: nothing -> list<record> {
    assert equal ($files | uniq) $files $"crash-reports: a record read twice shows its crash twice: ($files | str join ' ')"
    assert ($files | all { str starts-with "/" }) $"crash-reports: a path that depends on the working directory: ($files | str join ' ')"
    let found = $files | each {|file|
        crash-list (crash-read $file) | each {|crash|
            let cause = $crash.error | lines | get --optional 0 | default ""
            report note crash ($"dot ($crash.command) crashed in run ($crash.run) and has not gone through since: ($cause); "
                + $"dot log ($crash.run) --trace, the whole error in ($file)")
        }
    } | flatten

    if ($found | is-empty) { [(report ok crash "no crash record left by a dot command")] } else { $found }
}

# Status only, never an apply note: a machine without a vault yet is a choice, not a fault.
def vault []: nothing -> list<record> {
    assert (not ($VAULT_CONTAINER | path join | str starts-with "/")) $"vault: ($VAULT_CONTAINER | path join) leaves $HOME"
    if not (with-env {DOT_LAYER: user} { state-dir } | path join ...$VAULT_MODULE_RECORD | path exists) { return [] }
    if ($nu.home-dir | path join ...$VAULT_CONTAINER | path exists) { return [(report ok vault "the veracrypt container exists")] }
    [(report note vault "no veracrypt container yet; create one in a terminal with: veracrypt-vault create [size]")]
}

# A reclaim home-dirs left alone stays until merged, so it is a standing state here, not an apply note.
def reclaim []: nothing -> list<record> {
    if not (with-env {DOT_LAYER: user} { state-dir } | path join ...$XDG_MODULE_RECORD | path exists) { return [] }
    let conflicts = reclaim-conflicts
    assert ($conflicts | all { not ($in.name | str starts-with "/") }) $"reclaim: a dir outside $HOME: ($conflicts | to nuon)"
    let found = $conflicts | each {|r|
        report note reclaim $"base/xdg left ~/($r.name) in place, (reclaim-target $r) exists too: merge them by hand"
    }
    if ($found | is-empty) { [(report ok reclaim "every reclaimed dir is out of $HOME")] } else { $found }
}

# Where a file runs as this user's code: anyone able to write one there acts as the user.
const CODE_DIRS = [".config/systemd/user" ".config/environment.d" ".config/zsh" ".config/nushell" ".local/bin" ".local/share/nushell"]
const WRITABLE_SHOWN = 3

# World-writable entries in the dirs the user's shells and units run code from (umask 0 once left 300k of them).
def writable []: nothing -> list<record> {
    assert ($CODE_DIRS | all { not ($in starts-with "/") }) $"writable: an absolute dir leaves $HOME: ($CODE_DIRS | str join ' ')"
    let dirs = $CODE_DIRS | each {|dir| $nu.home-dir | path join $dir } | where {|dir| $dir | path exists }
    if ($dirs | is-empty) { return [] }
    let found = ^find ...$dirs -xdev -perm -o+w ! -type l ! -type s | complete | get stdout | lines
    if ($found | is-empty) { return [(report ok writable "no world-writable file where the shells and units run code from")] }
    let shown = $found | first $WRITABLE_SHOWN | str join " "
    [(report FAIL writable $"($found | length) world-writable, like ($shown): chmod go-w them")]
}

def secrets []: nothing -> list<record> {
    assert ($WITNESS | str starts-with $"($REPO)/") $"secrets: ($WITNESS) says nothing of this checkout's lock"
    if not (profile-has secrets) { return [] }

    if not (secret-is-plaintext $WITNESS) {
        return [(report note secrets "locked, so not audited: dot secrets unlock")]
    }

    let found = audit-findings | where level != ok
    if ($found | is-empty) { return [(report ok secrets "unlocked, every credential within its rotation limit")] }

    assert ($found | all { $in.level in [note fail] }) $"secrets: a finding of another level: ($found.level | uniq | str join ' ')"
    $found | each { report (if $in.level == fail { "FAIL" } else { "note" }) secrets $in.text }
}

def preserved []: nothing -> list<record> {
    [user system] | each {|layer|
        let report = with-env {DOT_LAYER: $layer} { preserve-report }
        assert ($report starts-with $PRESERVED_PREFIX) $"preserved: the ($layer) report changed its form: ($report)"
        let line = $report | str replace $PRESERVED_PREFIX ""
        report (if ($line | str starts-with none) { "ok" } else { "note" }) preserved $line
    }
}

# The health checks, run side by side, their records in check order. system: the loaded system layer or null.
def checks-run [system: any = null]: nothing -> list<record> {
    if $system != null { assert ("modules" in $system) $"checks-run: no system layer: ($system | columns | str join ' ')" }
    let crash_files = [(with-env {DOT_LAYER: user} { state-dir }) $SYSTEM_STATE] | uniq | each { crash-file ($in | path join runs) }
    let records = [
        {|| failures} {|| crash-reports $crash_files} {|| config-pending} {|| pending-reports (pending-recorded)} {|| reboot}
        {|| invariants} {|| apparmor} {|| snapshot} {|| packages $system} {|| pacnew} {|| stuck} {|| firewall} {|| luks} {|| units}
        {|| hooks} {|| cores} {|| vault} {|| reclaim} {|| writable} {|| secrets} {|| preserved}
    ] | par-each --keep-order {|c| do $c } | flatten
    assert ($records | is-not-empty) "checks-run: no check ran, that is no healthy machine"
    $records
}

# Every check's records in order; pending work reads FAIL, as readers expect, with pending: true to tell it apart.
export def doctor-checks [--system-ctx: record]: nothing -> list<record> {
    if $system_ctx != null {
        assert ($system_ctx.layer == system) $"doctor-checks: the ($system_ctx.layer?) layer's packages are not root's"
    }
    checks-run $system_ctx | each {|r|
        {level: (if $r.level == $TODO { "FAIL" } else { $r.level }), check: $r.check, text: $r.text, pending: ($r.level == $TODO)}
    }
}

# The lines of `dot status`: the checks by level, what needs action first, then the count of each level.
export def doctor-lines [records: list<record>]: nothing -> list<string> {
    assert ($records | all { $in.text != "" }) $"doctor-lines: a check that says nothing: ($records | where text == '' | get check | str join ' ')"
    let by_level = $LEVELS | each {|level| {level: $level, records: ($records | where level == $level)} }
    let lines = $by_level | get records | flatten | each {|r| $"($r.level | fill --width 4)  ($r.check | fill --width 10) ($r.text)" }
    assert equal ($lines | length) ($records | length) "doctor-lines: a check of an unknown level is not printed"
    $lines ++ ["" ($by_level | each { $"($in.records | length) ($in.level)" } | str join ", ")]
}

# Prints every check (--brief: only the FAIL and pending lines as "<check>: <text>"); true when one failed or is pending.
export def doctor-run [--brief]: nothing -> bool {
    let records = checks-run
    let failed = $records | where level in ["FAIL" $TODO]
    if $brief { $failed | each { print $"($in.check): ($in.text)" } | ignore } else { print (doctor-lines $records | str join "\n") }
    $failed | is-not-empty
}
