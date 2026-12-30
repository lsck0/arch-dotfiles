use std/assert
use ../lib/log.nu [log-err]
use ../lib/state.nu [xdg file-trim file-lines admin ADMIN_GROUP save-atomic]
export use ../lib/state.nu [unit-active]
use ../lib/usage.nu [die]
use ../lib/proc.nu [succeeds]
use ../lib/network.nu [TRUSTED_NETWORK WG_IFACE]
# the shell's own bounded ipc call, shared with its action scripts and the wallpaper switch
export use ../../configs/desktop/quickshell/config/scripts/lib/shell.nu [shell-call]

export const TOGGLES_DIR = path self .
export const DOT = path self ../dot.nu
const ROOT_HELPER = "/usr/local/bin/toggle-root"
const IPC_TIMEOUT_S = 3
const LOCK_BUSY_EXIT = 75
# a latest-run press waits this long for the flip before it, a stuck one included, then says it is still switching
const LOCK_WAIT_S = 120
const EXIT_CODE_MAX = 255
# 0 to 2 are a script's own, from 126 on the shell's and a signal's
const EXIT_CODES_FREE = 3..125
# what a flip reruns itself with: TOGGLE_LOCK_HELD names a lock never waited for, TOGGLE_LATEST a press that may be stale
const RERUN_VARS = [TOGGLE_LOCK_HELD TOGGLE_LATEST]
const SWITCH_KEYS = [label is-on on off]
const SWITCH_KEYS_OPTIONAL = [available missing text]
const RADIOS = [wifi wwan]
export const PROTON_LINK = "/sys/class/net/proton0"
export const HOMELAB_LINK = $"/sys/class/net/($WG_IFACE)"
# the tunnel pressed last, by name: toggle-route and toggle-vpn raise one each, under a lock each
const TUNNEL_WANT = "tunnel-want"
const TUNNELS = {homelab: "Homelab VPN", proton: ProtonVPN}

# The state file of a toggle; --volatile puts it on tmpfs, for state whose tool resets on boot (tlp, rfkill ids).
export def state-file [name: string, --volatile]: nothing -> path {
    assert ($name != "") "state-file: a state without a name is the directory of all of them"
    assert (($name | path basename) == $name) $"state-file: ($name) leaves the toggles' directory"
    let dir = if $volatile { xdg runtime toggles } else { xdg state toggles }
    mkdir $dir
    $dir | path join $name
}

# The stored state, "off" when none.
export def state-get [name: string, --volatile]: nothing -> string {
    file-trim (state-file $name --volatile=$volatile) off
}

export def state-set [name: string, value: string, --volatile]: nothing -> nothing {
    assert (($value | str trim) != "") $"state-set: ($name) set to nothing reads as unset, state-clear says so"
    assert ($value !~ "\n") $"state-set: ($name) is one line, not ($value)"
    $value | save-atomic (state-file $name --volatile=$volatile)
}

export def state-clear [name: string, --volatile]: nothing -> nothing {
    rm --force (state-file $name --volatile=$volatile)
}

# Raises a completed external's last stderr line on failure: nushell's own error for a failed external names no cause.
export def failure-raise [what: string]: record -> nothing {
    let run = $in
    assert ("exit_code" in $run) $"failure-raise: ($what) was not run through complete"
    assert ($what != "") "failure-raise: a failure that names no command"
    if $run.exit_code != 0 {
        let cause = $run.stderr | str trim | lines | last 1 | str join ""
        error make {msg: (if $cause != "" { $cause } else { $"($what) exited ($run.exit_code)" })}
    }
}

export def proton-up []: nothing -> bool {
    assert ($PROTON_LINK =~ '^/sys/class/net/[^/]+$') $"proton-up: ($PROTON_LINK) is no link, it would always or never be up"
    $PROTON_LINK | path exists
}

# Takes proton's tunnel down, a no-op without one.
export def proton-down []: nothing -> nothing {
    if not (proton-up) { return }
    assert (which protonvpn | is-not-empty) $"proton-down: ($PROTON_LINK) is up without the cli that takes it down"
    let run = ^protonvpn disconnect | complete
    # the cli can exit 1 without a word after its tunnel is down (its location fetch after disconnect): proton0 decides
    if (proton-up) { $run | failure-raise protonvpn }
}

# Takes the homelab's tunnel down, a no-op without one.
export def homelab-down []: nothing -> nothing {
    assert ($HOMELAB_LINK != $PROTON_LINK) "homelab-down: proton's link counts as the homelab's"
    if not ($HOMELAB_LINK | path exists) { return }
    # the other toggle may take it down in the same moment, which fails one of the two: the link decides
    try { root-run wg down } catch {|err| if ($HOMELAB_LINK | path exists) { error make {msg: $err.msg} } }
    assert (not ($HOMELAB_LINK | path exists)) "homelab-down: wg-quick left the link up"
}

# Stored before a switch raises its tunnel, so of two switches at once the later press is known to both.
export def tunnel-want-set [tunnel: string]: nothing -> nothing {
    assert ($tunnel in $TUNNELS) $"tunnel-want-set: ($tunnel) is none of ($TUNNELS | columns | str join ', ')"
    state-set $TUNNEL_WANT $tunnel --volatile
}

# After a switch raised its tunnel: takes it down again and fails when the other one was pressed meanwhile.
export def tunnel-want-check [tunnel: string, down: closure]: nothing -> nothing {
    assert ($tunnel in $TUNNELS) $"tunnel-want-check: ($tunnel) is none of ($TUNNELS | columns | str join ', ')"
    let want = state-get $TUNNEL_WANT --volatile
    assert ($want in $TUNNELS) $"tunnel-want-check: ($want) was never pressed"
    if $want != $tunnel {
        do $down
        error make {msg: $"($TUNNELS | get $want) was switched on meanwhile"}
    }
}

# Passes a completed external's output on, then raises its failure.
def raise-failed [what: string]: record -> nothing {
    let run = $in
    assert ("stdout" in $run) $"raise-failed: the output of ($what) was not captured"
    assert ("stderr" in $run) $"raise-failed: the errors of ($what) were not captured"
    if $run.stdout != "" { print --no-newline $run.stdout }
    if $run.stderr != "" { print --stderr --no-newline $run.stderr }

    $run | failure-raise $what
}

# Runs the root helper through pkexec; a non-admin is turned away before its password dialog.
export def root-run [...args: string]: nothing -> nothing {
    assert ($ROOT_HELPER | str starts-with "/usr/local/bin/") $"root-run: 49-toggles.rules knows no ($ROOT_HELPER)"
    assert ($args | is-not-empty) "root-run: toggle-root needs a verb"
    # nu would evaluate --flag=(expr) in root's argv
    assert ($args | all { not ($in | str starts-with "-") }) $"root-run: toggle-root takes no flag: ($args | str join ' ')"
    assert ("" not-in $args) $"root-run: an empty word in ($args | to nuon)"
    if not (admin) {
        error make {msg: $"refused, this user is not in group ($ADMIN_GROUP): switch it from an admin login"}
    }

    let run = ^pkexec $ROOT_HELPER ...$args | complete
    # 126: the dialog was dismissed; pkexec's own refusals (127) name themselves on stderr
    if $run.exit_code == 126 {
        if $run.stderr != "" { print --stderr --no-newline $run.stderr }
        error make {msg: "authorization cancelled"}
    }

    $run | raise-failed $"toggle-root ($args | str join ' ')"
}

# The calling script's flock, which the kernel drops with its holder, so a killed flip never blocks the next press;
# flock holds it itself (--close), so a child the flip leaves running never keeps it.
def lock-file []: nothing -> path {
    let script = $env.CURRENT_FILE | path basename
    assert ($script =~ '^toggle-.+\.nu$') $"lock-file: ($script) is no toggle, its presses would share a foreign lock"
    state-file $"($script).flock" --volatile
}

# Reruns the calling script with `args` and `vars` in its environment under its flock, taken as the `wait` flags say, and
# returns the exit code; 75, with a toast, when the lock stayed busy.
def flock-rerun [label: string, wait: list<any>, vars: record, args: list<string>]: nothing -> int {
    assert ($wait.0? in [--nonblock --wait]) $"flock-rerun: flock would wait without end on ($wait | str join ' ')"
    let told = $vars | columns
    assert (($told | length) == 1) $"flock-rerun: a press either holds the lock or is the latest, not ($told)"
    assert ($told.0 in $RERUN_VARS) $"flock-rerun: nothing reads ($told.0)"
    assert ($LOCK_BUSY_EXIT in $EXIT_CODES_FREE) $"flock-rerun: ($LOCK_BUSY_EXIT) for a busy lock is some failure's code too"
    assert ($args | is-not-empty) $"flock-rerun: ($label) would rerun its bare call, a press of its own"
    let code = try {
        with-env $vars {
            ^flock ...$wait --close --conflict-exit-code $LOCK_BUSY_EXIT (lock-file) nu --no-config-file $env.CURRENT_FILE ...$args
        }
        0
    } catch {|err| $err.exit_code? | default 1 }

    assert ($code in 0..$EXIT_CODE_MAX) $"flock-rerun: ($label) left ($code), no exit code"
    if $code == $LOCK_BUSY_EXIT { notify $label "Still switching" }
    $code
}

# A press while another flip runs gets 75, never queued.
def locked-rerun [label: string, ...args: string]: nothing -> int {
    assert ($env.TOGGLE_LOCK_HELD? != (lock-file)) $"locked-rerun: ($label) already runs under its lock, it would find itself busy"
    flock-rerun $label [--nonblock] {TOGGLE_LOCK_HELD: (lock-file)} $args
}

# For an n-state toggle, whose `args` name its own apply command; a press meanwhile exits 75.
export def exclusive-run [label: string, ...args: string]: nothing -> nothing {
    assert ($args.0? | default "" | str starts-with "_") $"exclusive-run: ($args.0?) is no apply verb, a public one takes the lock again"
    let code = locked-rerun $label ...$args
    if $code != 0 { exit $code }
}

# The latest press of a latest-run toggle, "<press id>\t<state>", beside its flock.
def want-file []: nothing -> path { state-file $"($env.CURRENT_FILE | path basename).want" --volatile }

# For an n-state toggle whose presses come faster than its apply: the press stores the state it wants, waits for the
# flock and reruns the calling script with `args`, whose apply verb starts with `latest-superseded`. A press a later one
# replaced while it waited applies nothing, so a burst ends where its last press aimed and applies at most twice.
export def latest-run [label: string, want: string, ...args: string]: nothing -> nothing {
    assert ($args.0? | default "" | str starts-with "_") $"latest-run: ($args.0?) is no apply verb, a public one presses again"
    assert ($env.TOGGLE_LOCK_HELD? != (lock-file)) $"latest-run: ($label) would wait ($LOCK_WAIT_S) s for the lock it holds"
    assert ((want-file) != (lock-file)) "latest-run: a stored press would replace the lock others wait on"
    let token = $"(random uuid)\t($want)"
    $token | save-atomic (want-file)
    let code = flock-rerun $label [--wait $LOCK_WAIT_S] {TOGGLE_LATEST: $token} $args
    if $code != 0 { exit $code }
}

# Whether a later press replaced this latest-run apply, which then returns unapplied; --settle waits for more presses
# first, so a burst of them costs one apply. False when the verb was called directly.
export def latest-superseded [--settle: duration = 0sec]: nothing -> bool {
    let token = $env.TOGGLE_LATEST?
    assert ($settle < $LOCK_WAIT_S * 1sec) $"latest-superseded: settling for ($settle) outlasts the ($LOCK_WAIT_S) s a press waits"
    if $token == null { return false }
    assert ($token | str contains "\t") $"latest-superseded: ($token) is no press latest-run stored"
    sleep $settle
    (file-trim (want-file)) != $token
}

# The state the latest press aims at while one applies or waits, else null: a relative press (toggle, the next scale)
# steps from it, not from the state still showing.
export def latest-want []: nothing -> any {
    if (^flock --nonblock (lock-file) true | complete).exit_code == 0 { return null }
    file-trim (want-file) | split row "\t" | get 1?
}

# An error in the journal, tagged with the calling toggle.
export def toggle-log-err [message: string]: nothing -> nothing {
    let script = $env.PROCESS_PATH | path basename
    assert ($script | str starts-with "toggle-") $"toggle-log-err: the journal would name ($script), no toggle, for: ($message)"
    with-env {LOG_TAG: $script} { log-err $message }
}

export def toggle-run [name: string, ...args: string]: nothing -> any {
    let script = $TOGGLES_DIR | path join $"toggle-($name).nu"
    assert ($script | path exists) $"toggle-run: no toggle named ($name)"
    assert ($args | is-not-empty) $"toggle-run: a bare call of ($name) does whatever its default is"
    ^$script ...$args
}

# A machine without the module has no unit: the toggle is hidden there, not offered and failing.
export def unit-exists [unit: string]: nothing -> bool {
    assert ($unit =~ '\.(service|socket)$') $"unit-exists: ($unit) names no unit type"
    succeeds systemctl cat $unit
}

# An option's current value, as `dot set --json` reports it.
export def option-value [module: string, key: string]: nothing -> any {
    assert ($module =~ '^[^/]+/[^/]+$') $"option-value: ($module) is no <group>/<module>"
    assert ($key =~ '^[a-z][a-z0-9_]*$') $"option-value: ($key) is no option's key"
    let rows = ^nu --no-config-file $DOT set $module --json | from json | get modules.0.options | where key == $key
    assert (($rows | length) == 1) $"option-value: ($module) has ($rows | length) options named ($key)"
    $rows.0.value
}

# The links home-network.nu marked trusted, written by the system layer.
export def trusted-links []: nothing -> list<string> {
    assert ($TRUSTED_NETWORK | str starts-with "/run/") $"trusted-links: ($TRUSTED_NETWORK) would trust last boot's network"
    file-lines $TRUSTED_NETWORK
}

# Saved hyprland state is tagged with it, so a restarted compositor never replays the last one's.
export def hyprland-instance []: nothing -> string { $env.HYPRLAND_INSTANCE_SIGNATURE? | default "" }

# A volatile state of this compositor instance, null when none is stored or another instance stored it.
export def session-state-get [name: string]: nothing -> any {
    # the instance is "" outside Hyprland, so only the right end is trimmed
    let saved = try { open --raw (state-file $name --volatile) | str trim --right } catch { "" } | split row --number 2 " "
    if ($saved | length) == 2 and $saved.0 == (hyprland-instance) { $saved.1 }
}

export def session-state-set [name: string, value: string]: nothing -> nothing {
    assert ($value != "") $"session-state-set: ($name) set to nothing reads as another instance's"
    assert (($value | str trim) == $value) $"session-state-set: ($name) would lose the space around '($value)'"
    state-set $name $"(hyprland-instance) ($value)" --volatile
}

# Also pings the bar, so nothing polls; TOGGLES_QUIET=1 (a combined toggle's parts) drops only the success toast,
# TOGGLES_SILENT=1 (a background retry that goes on by itself) the failure's too.
export def notify [summary: string, body: string, --critical]: nothing -> nothing {
    assert ($summary != "") $"notify: a toast without a title: ($body)"
    assert ($body != "") $"notify: a toast that says only ($summary)"
    assert ($summary !~ "\n") $"notify: a toast's title is one line, not ($summary)"
    shell-call toggles changed ($env.PROCESS_PATH | path basename) | complete | ignore

    if $env.TOGGLES_SILENT? == "1" or (not $critical and $env.TOGGLES_QUIET? == "1") { return }

    let urgency = if $critical { [-u critical] } else { [] }
    ^timeout $IPC_TIMEOUT_S notify-send -a toggles ...$urgency $summary $body | complete | ignore
}

# The one failure toast: "Switch to <target> failed, now <state>: <cause>", target and state where they are known.
export def notify-failed [label: string, cause: string, --to: string, --now: string]: nothing -> nothing {
    assert ($to != "") $"notify-failed: ($label) failed to switch to nothing, leave --to out"
    assert ($now != "") $"notify-failed: ($label) is now nothing, leave --now out"
    let to = if $to != null { $" to ($to)" } else { "" }
    let now = if $now != null { $", now ($now)" } else { "" }
    notify $label $"Switch($to) failed($now): ($cause)" --critical
}

# The element after `current` in the input list, wrapping; the first when `current` is not in it.
export def cycle-next [current: any]: list -> any {
    let list = $in
    assert ($list | is-not-empty) $"cycle-next: nothing comes after ($current)"
    assert (($list | uniq | length) == ($list | length)) $"cycle-next: a state twice in ($list | str join ', ') hides those after the second"
    let index = $list | enumerate | where item == $current | get index.0? | default (-1)
    let next = $list | get (($index + 1) mod ($list | length))
    assert ($next != $current or ($list | length) == 1) $"cycle-next: ($current) is its own successor in ($list | str join ', ')"
    $next
}

# One line and exit 2 for a state an n-state toggle does not have.
export def state-check [what: string, state: string, states: list<string>]: nothing -> nothing {
    assert ($what != "") $"state-check: the refusal of ($state) names no toggle"
    assert ($states | is-not-empty) $"state-check: ($what) has no states"
    assert ("" not-in $states) $"state-check: ($what) counts nothing as a state"
    if $state not-in $states { die --misuse $"($what) is one of ($states | str join ', ')" }
}

# The record status.nu, the menu, the bar and settings read; `states` lists the resting value first.
export def status-record [
    label: string, state: string, --text: string, --states: list<string> = [], --available = true
]: nothing -> record {
    let script = $env.PROCESS_PATH | path basename
    assert ($script =~ '^toggle-.+\.nu$') $"status-record: ($label) runs as ($script), no toggle's name"
    assert ($label != "") $"status-record: ($script) has no label"
    assert ($state != "") $"status-record: ($script) is in no state"
    assert ($"($label)($text)" !~ "\n") $"status-record: ($script) would take several rows of the menu: ($text)"
    assert (($states | uniq | length) == ($states | length)) $"status-record: ($script) lists a state twice: ($states | str join ', ')"

    {
        name: ($script | str replace --regex '^toggle-(.*)\.nu$' '$1')
        label: $label
        state: $state
        text: ($text | default $state)
        states: $states
        on: (($states | is-not-empty) and $state != $states.0)
        available: $available
    }
}

# `get` prints the state alone, `get --json` the whole record.
export def status-print [status: record, json: bool]: nothing -> any {
    assert ("state" in $status) $"status-print: no state in ($status | to nuon)"
    if $json { $status | to json --raw } else { $status.state }
}

# get/on/off/toggle for a switch, one flip at a time; an on/off closure may return {said: <body>} to replace the toast.
# `text` says in a word why the switch is where it is (home, no network), null for the plain state.
# A switch with `missing` fails a flip with that text while `available` says false, before on or off runs.
export def switch-run [switch: record, action: string, --json]: nothing -> any {
    let known = $SWITCH_KEYS ++ $SWITCH_KEYS_OPTIONAL
    let keys = $switch | columns
    assert ($SWITCH_KEYS | all { $in in $keys }) $"switch-run: ($keys | str join ' ') lacks one of ($SWITCH_KEYS | str join ' ')"
    assert ($keys | all { $in in $known }) $"switch-run: ($switch.label) has a key nothing reads: ($keys | str join ' ')"
    let probes = [$switch.is-on $switch.on $switch.off]
    assert ($probes | all { ($in | describe) == closure }) $"switch-run: ($switch.label) ran a probe or a flip while it was described"
    assert ($switch.missing? != "") $"switch-run: ($switch.label) refuses without saying what is missing"
    assert ("missing" not-in $switch or "available" in $switch) $"switch-run: ($switch.label) says what is missing but never looks"
    let available_get = {|| if "available" in $switch { do $switch.available } else { true } }
    let state_get = {|available| if $available and (do $switch.is-on) { "on" } else { "off" } }

    match $action {
        get => {
            let status = try {
                let available = do $available_get
                let text = if "text" in $switch { do $switch.text }
                status-record $switch.label (do $state_get $available) --text $text --states [off on] --available=$available
            } catch {
                # a probe that fails cannot say the switch is missing: shown, as an error
                status-record $switch.label error --available=(try { do $available_get } catch { true })
            }

            status-print $status $json
        }
        on | off | toggle => {
            # the flip reruns under the lock; a busy press is told so and exits 0
            if $env.TOGGLE_LOCK_HELD? != (lock-file) {
                let code = locked-rerun $switch.label $action
                if $code not-in [0 $LOCK_BUSY_EXIT] { exit $code }
                return
            }

            let fail = {|cause, to|
                notify-failed $switch.label $cause --to $to
                toggle-log-err $cause
                exit 1
            }

            # an explicit on/off whose state cannot be read runs anyway
            let current = try { do $state_get (do $available_get) } catch {|err|
                if $action == toggle { do $fail $"its state cannot be read: ($err.msg)" null }
                null
            }

            if $action == $current {
                notify $switch.label $"Already ($action)"
                return
            }

            let action = if $action != toggle { $action } else if $current == on { "off" } else { "on" }
            assert ($action in [on off]) $"switch-run: ($switch.label) is told to turn ($action)"
            if "missing" in $switch and not (do $available_get) { do $fail $switch.missing $action }
            let result = try { do ($switch | get $action) } catch {|err| do $fail $err.msg $action }

            # anything else it returned is an external's captured stdout, passed on as it would have streamed
            let said = if ($result | describe) =~ '^record' { $result.said? } else {
                if ($result | is-not-empty) { print $result }
                null
            }

            notify $switch.label ($said | default $"Turned ($action)")
        }
        _ => {
            die --misuse $"unknown action '($action)', one of get [--json], on, off, toggle; --help says more"
        }
    }
}

# An admin away from the machine gets polkit's prompt (49-toggles.rules), anyone else a refusal without one.
def systemctl-ask []: nothing -> list<string> { if (admin) { [] } else { [--no-ask-password] } }

# A system service switched by start and stop, with its activating sockets, or the next client starts it again.
export def service-switch [label: string, unit: string, ...sockets: string]: nothing -> record {
    let units = [$unit ...$sockets]
    assert ($unit | str ends-with ".service") $"service-switch: ($label) is ($unit), no service"
    assert ($sockets | all { $in | str ends-with ".socket" }) $"service-switch: ($label) lists a unit that is no socket: ($sockets | str join ' ')"

    {
        label: $label
        available: {|| unit-exists $unit }
        is-on: {|| $units | any {|u| unit-active $u } }
        on: {|| ^systemctl ...(systemctl-ask) start ...$units | complete | raise-failed $"systemctl start ($unit)" }
        off: {|| ^systemctl ...(systemctl-ask) stop ...$units | complete | raise-failed $"systemctl stop ($unit)" }
    }
}

# nmcli's answer; a failure (NetworkManager down) raises, so a probe reports `error`, not a radio off or missing.
export def --wrapped nmcli-read [...args: string]: nothing -> string {
    assert ("-t" in $args) $"nmcli-read: without -t the answer is a translated table: ($args | str join ' ')"
    assert ("-f" in $args) $"nmcli-read: without -f the columns are nmcli's to choose: ($args | str join ' ')"
    let run = ^nmcli ...$args | complete
    $run | failure-raise nmcli
    $run.stdout
}

# A switch for an nmcli radio; on fails without the hardware, which the soft switch alone would report enabled.
export def radio-switch [label: string, radio: string]: nothing -> record {
    assert ($radio in $RADIOS) $"radio-switch: ($radio) is none of ($RADIOS | str join ', ')"
    let hardware = $"($radio | str uppercase)-HW"
    let types = if $radio == wwan { [gsm wwan] } else { [$radio] }

    {
        label: $label
        available: {|| (which nmcli | is-not-empty) and (nmcli-read -t -f TYPE device | lines | any { $in in $types }) }
        is-on: {|| (nmcli-read -t -f $"($hardware),($radio | str uppercase)" radio) == "enabled:enabled\n" }
        on: {||
            if (nmcli-read -t -f $hardware radio | str trim) != enabled { error make {msg: $"no ($radio) hardware"} }
            ^nmcli radio $radio on | complete | failure-raise nmcli
        }
        off: {|| ^nmcli radio $radio off | complete | failure-raise nmcli }
    }
}
