# One install stage per boot: install, then config, which disarms the chain and reboots.

use log.nu *
use state.nu [EXIT_PENDING file-trim file-lines INSTALL_PASS_FILE SYSTEM_REPO CONFIG_ISSUE PENDING_ISSUE SECRETS_ISSUE]
use secrets.nu [secret-is-plaintext OWNER_WITNESS]
use system.nu [ENTRY]
use profile.nu [profile-has]
use cause.nu [failures-group names-shown ONLINE_ESCAPE SYSTEM_FIX]
use platform.nu [platform-load]
use options.nu [ROOT_OPTIONS_DIR]
use run.nu [log-tee-argv]
use proc.nu [succeeds retry]
use online.nu [network-offline offline-escape]
use pipeline.nu [pending-recorded pending-network]
use usage.nu [counted]

use std/assert
const REPO = path self ../..
const WITNESS = $REPO | path join $OWNER_WITNESS
export const STAGE_STATE_DIR = "/var/lib/dotfiles-stage"
export const STAGE_KEY_FILE = "/etc/cryptsetup-keys.d/root.key"
export const STAGE_MKINITCPIO_DROPIN = "/etc/mkinitcpio.conf.d/dotfiles-stage.conf"
export const STAGE_SUDOERS_DROPIN = "/etc/sudoers.d/zz-dotfiles-stage"
export const STAGE_UNIT = "/etc/systemd/system/dotfiles-stage.service"
export const STAGE_ESP_MARKER = "/boot/dotfiles-stage-in-progress"
# the marker's text while the chain runs, and its first line once the chain stopped and was disarmed
export const STAGE_ESP_RUNNING = "a dotfiles install chain runs from this disk; the lsck0 iso will not erase it unattended"
export const STAGE_ESP_STOPPED = "stopped"
const ISSUE = "/etc/issue.d/dotfiles-stage.issue"
# a chain stopped before config and disarmed: what the console resumes it with
export const STAGE_NEXT = $STAGE_STATE_DIR | path join next
# the encrypted root the stage key opens, absent for an unencrypted install
export const STAGE_LUKS_DEVICE = $STAGE_STATE_DIR | path join luks-device
export const STAGE_STOPPED = $STAGE_STATE_DIR | path join stopped
# the passes each stage ran, counted before each one, so a pass that dies with the machine still counts
const ATTEMPTS_INSTALL = $STAGE_STATE_DIR | path join install-attempts
const ATTEMPTS_CONFIG = $STAGE_STATE_DIR | path join config-attempts
export const STAGE_RESUME = "dot internal stage"
const STAGE_STOP = "stop"
const DISARM_TRIES = 3
const DISARM_BACKOFF = 5sec
const EFIVARS = "/sys/firmware/efi/efivars"
const EFI_GLOBAL = "8be4df61-93ca-11d2-aa0d-00e098032b8c"
const EFI_ATTRS_NV_BS_RT = 0x[07 00 00 00]
const INSTALL_ATTEMPTS_MAX = 3
# config passes that died with the machine before the chain ends without one, so its passwordless sudo goes
const CONFIG_ATTEMPTS_MAX = 3
# the longest a config pass runs before it counts as failed; it installs no packages
const CONFIG_TIMEOUT = "2h"
# how long timeout waits after its TERM before it kills; GNU timeout takes s, m, h or d, not nushell's 1min
const CONFIG_KILL_AFTER = "1m"
# the wait before the reboot that retries an install pass, times the attempt
const INSTALL_BACKOFF = 1min
const INSTALL_FAILURES_SHOWN = 5
# the modules a network banner names as waiting behind the offline ones
const WAITING_SHOWN = 8
const FAILURES_INSTALL = "FAILURES.install"
const FAILURES_CONFIG = "FAILURES.config"
const ONLINE_POLICY = '"base/networkmanager": {untrusted_policy: firewall-only}'
const CRYPTSETUP_NO_KEY = 2
const REPORT_BEACON_TIMEOUT_S = 10
# a watcher's url (dot test, BOOTSTRAP_REPORT): the stages beacon to it, the chain's end reports to it
export const STAGE_REPORT = $STAGE_STATE_DIR | path join report
# the vm's virtio channel to the watcher, past any guest firewall (tor lockdown); stage-report.nu sends its logs there
export const REPORT_CHANNEL = "/dev/virtio-ports/lsck0.report"
# as root, from the root copy: sh -c's $1 the copy, $2 the user, $3 the checkout, $4 set when the chain stopped
const REPORT_RUN = 'nu --no-config-file "$1/scripts/lib/stage-report.nu" "$2" "$3" ${4:+--stopped}; '
# as root: no stage, no unit, no passwordless sudo; the attempts go too, so a resume (stage-rearm) counts from zero
const STOP_DISARM = ($"rm -f ($STAGE_NEXT) ($ATTEMPTS_INSTALL) ($ATTEMPTS_CONFIG); echo install > ($STAGE_STOPPED); "
    + $"systemctl disable dotfiles-stage.service; rm -f ($STAGE_SUDOERS_DROPIN); ")
# as root: the ESP marker of a chain disarmed for good, the disk key gone too
const STOP_MARK = $"echo ($STAGE_ESP_STOPPED) > ($STAGE_ESP_MARKER); "
# as root: sh -c's $1 sudoers rule, $2 drop-in, $3 next file, $4 stopped marker, $5 banner, $6 ESP marker, $7 its text
const STAGE_REARM = ('set -e; printf "%s" "$1" > "$2.new"; chmod 440 "$2.new"; visudo -cqf "$2.new"; mv -f "$2.new" "$2"; '
    + 'echo install > "$3"; rm -f "$4" "$5"; echo "$7" > "$6"; systemctl enable dotfiles-stage.service')

const STAGES = [install config]
# what report-beacon tells the watcher
const BEACONS = [install-ok install-failed config-ok config-failed chain-fail]
# a duration as GNU timeout reads it
const GNU_DURATION = '^\d+[smhd]$'

def note [message: string]: nothing -> nothing {
    assert ($message != "") "note: nothing to log"
    log-info $message
    $"(date now | format date '%+') ($message)\n" | ^sudo tee -a ($STAGE_STATE_DIR | path join log) | ignore
}

# A login banner (/etc/issue.d), root's.
def banner-write [file: path, text: string]: nothing -> nothing {
    assert ($file | str starts-with "/etc/issue.d/") $"banner-write: agetty shows no ($file)"
    assert (($text | str trim) != "") $"banner-write: an empty banner in ($file)"
    ^sudo mkdir -p ($file | path dirname)
    $"\n($text)\n\n" | ^sudo tee $file out> /dev/null
}

# A beacon to the watcher at url, and over the vm's channel when there is one; --sudo when the channel is root's.
export def report-beacon-send [url: string, tag: string, --sudo]: nothing -> nothing {
    assert ($tag =~ '^[a-z-]+$') $"report-beacon-send: ($tag) is no word of a url"
    assert ($REPORT_CHANNEL | str starts-with "/dev/") $"report-beacon-send: ($REPORT_CHANNEL) is no device, tee would make a file"
    ^curl -s -m $REPORT_BEACON_TIMEOUT_S $"($url)/beacon/($tag)" | complete | ignore
    if not ($REPORT_CHANNEL | path exists) { return }
    let line = $"beacon ($tag)\n"
    if $sudo { $line | ^sudo tee $REPORT_CHANNEL | complete | ignore } else { $line | ^tee $REPORT_CHANNEL | complete | ignore }
}

def report-beacon [tag: string]: nothing -> nothing {
    assert ($tag in $BEACONS) $"report-beacon: the watcher knows no ($tag)"
    if not ($STAGE_REPORT | path exists) { return }
    # portmaster blocks the watcher; only a test install has a report url
    do { ^sudo systemctl stop portmaster.service } | complete | ignore
    report-beacon-send (open --raw $STAGE_REPORT | str trim) $tag --sudo
}

def disarm []: nothing -> bool {
    assert ($STAGE_KEY_FILE | str starts-with "/") $"disarm: the disk key ($STAGE_KEY_FILE) is looked up in the working directory"
    let device = file-trim $STAGE_LUKS_DEVICE
    let armed = succeeds sudo test -f $STAGE_KEY_FILE

    if $device == "" and $armed { return false }

    if $device != "" and $armed {
        let status = (^sudo cryptsetup open --test-passphrase --key-file $STAGE_KEY_FILE $device | complete).exit_code

        if $status == 0 {
            if not (succeeds sudo cryptsetup luksRemoveKey $device $STAGE_KEY_FILE) { return false }
        } else if $status != $CRYPTSETUP_NO_KEY {
            return false
        }

        ^sudo rm -f $STAGE_KEY_FILE
        # config runs only once this holds; fired, the stage file still says config and the next boot tries again
        assert (not (succeeds sudo test -e $STAGE_KEY_FILE)) $"disarm: ($STAGE_KEY_FILE) is there after its removal"
    }

    ^sudo rm -f $STAGE_MKINITCPIO_DROPIN
    true
}

# The stage chain's passwordless sudo for its user, as bootstrap arms it.
export def stage-sudoers [user: string]: nothing -> string {
    # a login of these characters is a group, an alias, a list or a comment to sudoers
    assert ($user =~ '^[^\s%#+!,:=()"\\]+$') $"stage-sudoers: '($user)' is no plain login"
    assert ($user != "ALL") "stage-sudoers: ALL is everyone"
    let rule = $"($user) ALL=\(ALL:ALL\) NOPASSWD: ALL\nDefaults:($user) verifypw=any\n"
    assert (($rule | lines | length) == 2) $"stage-sudoers: ($rule | lines | length) lines for ($user)"
    $rule
}

# disarm, retried: a device busy for a moment is no reason to keep the key
def disarm-retried []: nothing -> bool {
    assert ($DISARM_TRIES > 0) "disarm-retried: the key would stay without one try"
    retry $DISARM_TRIES $DISARM_BACKOFF { disarm }
}

# What follows a stage: config once any install pass went through, else install again, or the stop past the max.
export def stage-next [stage: string, status: int, passed: bool, attempts: int]: nothing -> record {
    assert ($stage in $STAGES) $"stage-next: no stage '($stage)'"
    assert ($attempts >= 0) $"stage-next: ($attempts) attempts"
    let ok = $status in [0 $EXIT_PENDING]
    if $stage == "config" { return {ok: $ok, next: ""} }
    if $passed { return {ok: $ok, next: "config"} }
    let next = if $attempts >= $INSTALL_ATTEMPTS_MAX { $STAGE_STOP } else { "install" }
    # config after no pass would disarm a bare system
    assert ($next != "config") $"stage-next: config without an install pass after ($attempts) attempts"
    assert ($next == "install" or $attempts >= $INSTALL_ATTEMPTS_MAX) $"stage-next: stops after ($attempts) of ($INSTALL_ATTEMPTS_MAX) attempts"
    {ok: $ok, next: $next}
}

# A stage's command: only config is bounded, a hung one keeps the passwordless sudo; install's downloads may take hours.
export def stage-argv [stage: string, dot: list<string>]: nothing -> list<string> {
    assert ($stage in $STAGES) $"stage-argv: no stage '($stage)'"
    assert ($dot | is-not-empty) $"stage-argv: no dot to run ($stage) with"
    if $stage == "install" { return [...$dot apply --packages] }
    assert ($CONFIG_TIMEOUT =~ $GNU_DURATION) $"stage-argv: timeout refuses ($CONFIG_TIMEOUT)"
    assert ($CONFIG_KILL_AFTER =~ $GNU_DURATION) $"stage-argv: timeout refuses --kill-after=($CONFIG_KILL_AFTER)"
    [timeout $"--kill-after=($CONFIG_KILL_AFTER)" $CONFIG_TIMEOUT ...$dot apply]
}

# How the banner gets a fail-closed machine online: ONLINE_ESCAPE where dot set may write the options, else a root edit.
def online-escape [options_file: any]: nothing -> record {
    assert ($options_file == null or ($options_file | str starts-with "/")) $"online-escape: ($options_file) means nothing at a login"
    if $options_file == null or not ($options_file | str starts-with $ROOT_OPTIONS_DIR) {
        return {how: "Log in and get online with:", command: $ONLINE_ESCAPE}
    }
    {how: $"Log in, set ($ONLINE_POLICY) in root's options and apply:", command: $"sudoedit ($options_file) && ($SYSTEM_FIX)"}
}

# The banner's way online; --portal: a dot apply follows within the captive portal window, which no reboot would.
def online-lines [options_file: any, offline: list<string>, --portal]: nothing -> list<string> {
    let way = offline-escape $offline --portal=$portal

    if $way != null {
        return [$way.why ...(if $way.command == null { [] } else { [$"  ($way.command) && dot apply"] })]
    }

    let escape = online-escape $options_file
    let lines = [$"Offline or on an untrusted network? ($escape.how)" $"  ($escape.command)"]
    assert ($lines | all { $in !~ '\n' }) $"online-lines: a banner line of two: ($lines | to nuon)"
    $lines
}

def failures-shown [failures: list<string>]: nothing -> list<string> {
    failures-group $failures | first $INSTALL_FAILURES_SHOWN | each { $"  ($in)" }
}

# The login banner of a chain stopped before config: what failed, that it is disarmed, how to get online and resume.
export def install-banner [attempts: int, failures: list<string>, --key-kept, --options-file: string, --offline: string = ""]: nothing -> string {
    assert ($attempts >= 1) $"install-banner: stopped after ($attempts) attempts"
    let shown = failures-shown $failures

    let disarmed = if $key_kept {
        "The temporary disk key could not be removed: the disk still unlocks without its passphrase. sudo asks again."
    } else {
        "The chain is disarmed: the disk asks for its passphrase again, sudo for the password."
    }

    [
        $"dotfiles install chain stopped: the package install failed ($attempts) times, so config did not run."
        ...(if ($shown | is-empty) { [] } else { ["What failed:" ...$shown] })
        $disarmed
        ...(online-lines $options_file [$offline])
        "then resume the chain from here (sudo asks once, each boot of it asks for the disk passphrase):"
        $"  ($STAGE_RESUME)"
        $"Logs: ($STAGE_STATE_DIR)/log and install.log in the checkout."
    ] | str join "\n"
}

# The login banner of a finished chain whose config failed: disarmed like a clean one, only this says so.
export def config-banner [failures: list<string>, status: int]: nothing -> string {
    assert ($status not-in [0 $EXIT_PENDING]) $"config-banner: config went through, exit ($status)"
    let shown = failures-shown $failures

    [
        "dotfiles install chain finished, but its config stage failed: some modules are not applied."
        ...(if ($shown | is-empty) {
            [$"The config pass exited ($status) before dot recorded what failed: config.log in the checkout has why."]
        } else { ["What failed:" ...$shown] })
        "Fix what failed, then run `dot apply` at a terminal; this banner clears after one with no failure."
        $"Logs: config.log and ($FAILURES_CONFIG) in the checkout, `dot status`."
    ] | str join "\n"
}

# The login banner of a chain whose modules wait on the network: pending is no failure, so nothing else says it.
export def pending-banner [network: record, --options-file: string]: nothing -> string {
    assert ($network.offline | is-not-empty) "pending-banner: nothing waits on the network"
    let shown = $network.offline | first $INSTALL_FAILURES_SHOWN | each { $"  ($in)" }
    let more = ($network.offline | length) - ($shown | length)
    assert ($more >= 0) $"pending-banner: ($shown | length) of ($network.offline | length) offline modules shown"

    [
        "dotfiles install chain finished, but these modules wait on the network it could not reach:"
        ...$shown
        ...(if $more > 0 { [$"  and ($more) more, see `dot status`"] } else { [] })
        ...(if ($network.waiting | is-empty) { [] } else { [$"Waiting on them: (names-shown $network.waiting $WAITING_SHOWN)"] })
        ...(online-lines $options_file $network.offline --portal)
        "Once online, run `dot apply` at a terminal; this banner clears once no module waits on the network."
        "Logs: config.log in the checkout, `dot status`."
    ] | str join "\n"
}

# Disarms what leaves a stopped chain open (disk key, passwordless sudo, unit); only STAGE_RESUME retries it.
def install-stop [repo: path, attempts: int]: nothing -> nothing {
    assert ($attempts >= 1) $"install-stop: stops after ($attempts) attempts"
    assert (($env.USER? | default "") != "") "install-stop: the report would run for no user"
    let failures = file-lines ($repo | path join $FAILURES_INSTALL)
    let key_kept = not (disarm-retried)

    let options_file = try { (platform-load $repo).options_file } catch { null }
    # asked now, not per pass: the stop is where a person reads why
    let offline = network-offline | default ""

    let banner = install-banner $attempts $failures --key-kept=$key_kept --options-file=$options_file --offline=$offline
    banner-write $ISSUE $banner

    # the report runs from the root copy, which exists only once the install ran as root
    let report = if ($STAGE_REPORT | path exists) and ($SYSTEM_REPO | path join scripts lib stage-report.nu | path exists) { $REPORT_RUN } else {
        report-beacon chain-fail
        ""
    }

    # a kept disk key still unlocks the disk: the marker keeps calling the chain running, never safely stopped
    let mark = if $key_kept { "" } else { $STOP_MARK }
    let but_key = if $key_kept { " but for its disk key" } else { "" }
    let stopped = $"install: failed ($attempts) times, the chain stops before config and is disarmed($but_key), see the login banner"
    let kept = $"removing ($STAGE_SUDOERS_DROPIN) failed: passwordless sudo may remain, remove it as root"
    let stamp = date now | format date '%+'
    # one root shell: sudo stops being passwordless within it, so the outcome's log and banner lines are written there
    # too; the report sees the disarmed chain. $5 and $6 the log lines, $7 the banner's warning
    let outcome = ($"if test ! -e ($STAGE_SUDOERS_DROPIN); then printf '%s\\n' \"$5\" >> ($STAGE_STATE_DIR)/log; "
        + $"else printf '%s\\n' \"$6\" >> ($STAGE_STATE_DIR)/log; printf '%s\\n\\n' \"$7\" >> ($ISSUE); exit 1; fi")

    let ran = (^sudo sh -c $"($STOP_DISARM)($mark)($report)($outcome)" sh $SYSTEM_REPO $env.USER $repo stopped
        $"($stamp) ($stopped)" $"($stamp) install: ($kept)" $kept | complete)

    if $ran.exit_code == 0 {
        log-info $stopped
        return
    }

    log-err $"install: ($kept)"
    $"($kept)\n" | save --append ($repo | path join $FAILURES_INSTALL)
}

# A stopped chain resumed at the console: drop-in, unit and install stage back, but no disk key, so each boot asks.
def stage-rearm []: nothing -> nothing {
    if not (is-terminal --stdin) { error make {msg: $"the install chain stopped and is disarmed; resume it at the console: ($STAGE_RESUME)"} }
    assert (($env.USER? | default "") != "") "stage-rearm: a sudo rule for no user"
    assert ($STAGE_ESP_RUNNING != $STAGE_ESP_STOPPED) $"stage-rearm: the iso reads '($STAGE_ESP_RUNNING)' as a stopped chain"
    ^sudo sh -c $STAGE_REARM sh (stage-sudoers $env.USER) $STAGE_SUDOERS_DROPIN $STAGE_NEXT $STAGE_STOPPED $ISSUE $STAGE_ESP_MARKER $STAGE_ESP_RUNNING
    note "install: resumed at the console, the chain armed again without its disk key"
}

def boot-next-here []: nothing -> nothing {
    assert (($EFI_ATTRS_NV_BS_RT | bytes length) == 4) $"boot-next-here: efivarfs takes 4 bytes of attributes, not ($EFI_ATTRS_NV_BS_RT)"
    let current = $EFIVARS | path join $"BootCurrent-($EFI_GLOBAL)"
    if not ($current | path exists) { return }
    let entry = open --raw $current | into binary | bytes at 4..5
    let next = $EFIVARS | path join $"BootNext-($EFI_GLOBAL)"

    if ($next | path exists) { ^sudo chattr -i $next | complete | ignore }
    # efivarfs files are immutable; attributes and entry go in one write, as dd's single block
    let r = $EFI_ATTRS_NV_BS_RT | bytes add --end $entry | ^sudo dd $"of=($next)" bs=6 count=1 status=none | complete
    if $r.exit_code != 0 { note $"BootNext not set: ($r.stderr | str trim)" }
}

# Runs the stage named in the state dir's `next`, then arms the following one or disarms the chain.
export def stage-run [repo: path]: nothing -> nothing {
    # all before the first effect: fired, the stage file stays as it is and the next boot runs the same stage again
    assert ($repo | path join scripts dot.nu | path exists) $"stage-run: ($repo) is no checkout"
    assert ($STAGE_NEXT != $STAGE_STOPPED) $"stage-run: ($STAGE_NEXT) says both next and stopped"
    assert ($ATTEMPTS_INSTALL != $ATTEMPTS_CONFIG) $"stage-run: both stages count in ($ATTEMPTS_CONFIG)"
    assert ($INSTALL_ATTEMPTS_MAX >= 1) $"stage-run: the chain stops before its first of ($INSTALL_ATTEMPTS_MAX) install passes"
    # a system unit's PATH lacks the login's ~/.local/bin, where modules link the commands later modules run (fence)
    $env.PATH = $env.PATH | prepend ($nu.home-dir | path join .local bin) | uniq
    if not ($STAGE_NEXT | path exists) and ($STAGE_STOPPED | path exists) { stage-rearm }
    if not ($STAGE_NEXT | path exists) { error make {msg: "the install chain already finished, no stage left to run"} }
    let stage = open --raw $STAGE_NEXT | str trim
    if $stage not-in [install config] { error make {msg: $"unknown stage '($stage)' in ($STAGE_NEXT)"} }

    if $stage == "config" {
        if not (disarm-retried) {
            let message = $"dotfiles install chain stopped: the temporary disk key is still in place, see ($STAGE_STATE_DIR)/log"
            note $"disarm failed ($DISARM_TRIES) times, retrying next boot"
            banner-write $ISSUE $message
            # a watcher would otherwise poll until its chain timeout
            report-beacon chain-fail
            exit 1
        }

        ^sudo rm -f $ISSUE
    }

    note $"($stage): start"

    if $stage == "config" {
        try {
            ^nu --no-config-file ($repo | path join scripts lib internal.nu) migrate --baseline
            ^sudo ($SYSTEM_REPO | path join $ENTRY) migrate --baseline
        } catch {|e| note $"migrate --baseline failed: ($e.msg)" }
    }

    let attempts_file = if $stage == "install" { $ATTEMPTS_INSTALL } else { $ATTEMPTS_CONFIG }
    let attempts = (try { open --raw $attempts_file | into int } catch { 0 }) + 1

    if $stage == "install" and $attempts > $INSTALL_ATTEMPTS_MAX {
        install-stop $repo ($attempts - 1)
        exit 1
    }

    $"($attempts)\n" | ^sudo tee $attempts_file out> /dev/null
    # an unread counter would install forever; fired, the stage file is unchanged and the next boot counts on
    assert equal (open --raw $attempts_file | str trim) $"($attempts)" $"stage-run: ($attempts_file) does not hold ($attempts)"
    if $stage == "install" { ^sudo rm -f $INSTALL_PASS_FILE }

    let status = if $stage == "config" and $attempts > $CONFIG_ATTEMPTS_MAX {
        note $"config: ($attempts - 1) passes never finished, the chain ends without another"
        1
    } else {
        let cmd = stage-argv $stage [nu --no-config-file ($repo | path join scripts dot.nu)]
        # teed here, not by dot: the banner and the report point at <stage>.log, which must exist however dot exits
        let logged = log-tee-argv ($repo | path join $"($stage).log") $cmd
        try { "" | run-external ...$logged; 0 } catch {|e| $e.exit_code? | default 1 }
    }

    # config runs after a partial pass, its modules without packages pending; after no pass it would disarm a bare system
    let decided = stage-next $stage $status ($INSTALL_PASS_FILE | path exists) $attempts
    # pending modules wait on packages a later dot apply --packages brings; the stage itself went through
    note (if $decided.ok {
        $"($stage): ok(if $status == $EXIT_PENDING { ', some modules pending, see dot status' })"
    } else {
        $"($stage): failed, see ($stage).log"
    })
    report-beacon $"($stage)-(if $decided.ok { 'ok' } else { 'failed' })"

    if $decided.next == $STAGE_STOP {
        install-stop $repo $attempts
        exit 1
    }

    if $stage == "install" and $decided.next == "install" {
        let wait = $INSTALL_BACKOFF * $attempts
        note $"install: the package pass did not go through, attempt ($attempts)/($INSTALL_ATTEMPTS_MAX), retrying after a reboot in ($wait)"
        sleep $wait
    }

    note "rebooting"

    if ($decided.next | is-not-empty) {
        $"($decided.next)\n" | ^sudo tee $STAGE_NEXT out> /dev/null
        boot-next-here
        ^sudo systemctl reboot
        return
    }

    ^sudo fstrim /boot | complete | ignore

    if not $decided.ok {
        let failures = file-lines ($repo | path join $FAILURES_CONFIG)
        note "config: failed, the chain ends disarmed, see the login banner"
        banner-write $CONFIG_ISSUE (config-banner $failures $status)
    }

    let network = pending-network (pending-recorded)

    if ($network.offline | is-not-empty) {
        note $"config: (counted (($network.offline | length) + ($network.waiting | length)) module) left waiting on the network, see the login banner"
        let options_file = try { (platform-load $repo).options_file } catch { null }
        banner-write $PENDING_ISSUE (pending-banner $network --options-file=$options_file)
    }

    if (file-trim $STAGE_LUKS_DEVICE) != "" {
        note $"to rotate the disk's volume key \(slow, runs online\): sudo cryptsetup reencrypt (file-trim $STAGE_LUKS_DEVICE)"
    }

    if (profile-has secrets) and not (secret-is-plaintext $WITNESS) {
        let message = ("dotfiles secrets are still locked: the YubiKey was not recognized during the install chain.\n"
            + "Plug it in and run `dot apply` (or `dot secrets unlock`) to pull it in; this banner clears itself once unlocked.")
        note "secrets still locked, see the login banner"
        banner-write $SECRETS_ISSUE $message
    }

    boot-next-here
    # the report runs as root from the root copy, after the chain is disarmed, so it sees the finished system
    let report = if ($STAGE_REPORT | path exists) { $REPORT_RUN } else { "" }
    let disarm = ($"rm -f ($STAGE_SUDOERS_DROPIN); systemctl disable dotfiles-stage.service; "
        + $"rm -f ($STAGE_UNIT) ($STAGE_NEXT) ($STAGE_ESP_MARKER) ($ATTEMPTS_INSTALL) ($ATTEMPTS_CONFIG); ")

    ^sudo sh -c $"($disarm)($report)systemctl reboot" sh $SYSTEM_REPO $env.USER $repo
}
