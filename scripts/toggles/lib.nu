use ../lib/log.nu [log-err]
use ../lib/state.nu [xdg file-trim file-lines admin ADMIN_GROUP save-atomic]
export use ../lib/state.nu [unit-active]
use ../lib/usage.nu [die]
use ../lib/proc.nu [succeeds]
use ../lib/secrets.nu [secret-is-plaintext OWNER_WITNESS]
use ../lib/network.nu [TRUSTED_NETWORK]
# the shell's own bounded ipc call, shared with its action scripts and the wallpaper switch
export use ../../configs/desktop/quickshell/config/scripts/lib/shell.nu [shell-call]

export const TOGGLES_DIR = path self .
export const DOT = path self ../dot.nu
const ROOT_HELPER = "/usr/local/bin/toggle-root"
const IPC_TIMEOUT_S = 3
const LOCK_BUSY_EXIT = 75
# a latest-run press waits this long for the flip before it, a stuck one included, then says it is still switching
const LOCK_WAIT_S = 120
const WITNESS = path self ../.. | path join $OWNER_WITNESS

# The state file of a toggle; --volatile puts it on tmpfs, for state whose tool resets on boot (tlp, rfkill ids).
export def state-file [name: string, --volatile]: nothing -> path {
    let dir = if $volatile { xdg runtime toggles } else { xdg state toggles }
    mkdir $dir
    $dir | path join $name
}

# The stored state, "off" when none.
export def state-get [name: string, --volatile]: nothing -> string {
    file-trim (state-file $name --volatile=$volatile) off
}

export def state-set [name: string, value: string, --volatile]: nothing -> nothing {
    $value | save-atomic (state-file $name --volatile=$volatile)
}

export def state-clear [name: string, --volatile]: nothing -> nothing {
    rm --force (state-file $name --volatile=$volatile)
}

# Raises a completed external's last stderr line on failure: nushell's own error for a failed external names no cause.
export def failure-raise [what: string]: record -> nothing {
    let run = $in
    if $run.exit_code != 0 {
        let cause = $run.stderr | str trim | lines | last 1 | str join ""
        error make {msg: (if $cause != "" { $cause } else { $"($what) exited ($run.exit_code)" })}
    }
}

# Passes a completed external's output on, then raises its failure.
def raise-failed [what: string]: record -> nothing {
    let run = $in
    if $run.stdout != "" { print --no-newline $run.stdout }
    if $run.stderr != "" { print --stderr --no-newline $run.stderr }

    $run | failure-raise $what
}

# Runs the root helper through pkexec; a non-admin is turned away before its password dialog.
export def root-run [...args: string]: nothing -> nothing {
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
def lock-file []: nothing -> path { state-file $"($env.CURRENT_FILE | path basename).flock" --volatile }

# Reruns the calling script with `args` under its flock and returns the exit code; a press meanwhile gets 75, never queued.
def locked-rerun [label: string, ...args: string]: nothing -> int {
    let lock = lock-file
    let code = try {
        with-env {TOGGLE_LOCK_HELD: $lock} {
            ^flock --nonblock --close --conflict-exit-code $LOCK_BUSY_EXIT $lock nu --no-config-file $env.CURRENT_FILE ...$args
        }
        0
    } catch {|err| $err.exit_code? | default 1 }

    if $code == $LOCK_BUSY_EXIT { notify $label "Still switching" }
    $code
}

# For an n-state toggle, whose `args` name its own apply command; a press meanwhile exits 75.
export def exclusive-run [label: string, ...args: string]: nothing -> nothing {
    let code = locked-rerun $label ...$args
    if $code != 0 { exit $code }
}

# The latest press of a latest-run toggle, "<press id>\t<state>", beside its flock.
def want-file []: nothing -> path { state-file $"($env.CURRENT_FILE | path basename).want" --volatile }

# For an n-state toggle whose presses come faster than its apply: the press stores the state it wants, waits for the
# flock and reruns the calling script with `args`, whose apply verb starts with `latest-superseded`. A press a later one
# replaced while it waited applies nothing, so a burst ends where its last press aimed and applies at most twice.
export def latest-run [label: string, want: string, ...args: string]: nothing -> nothing {
    let token = $"(random uuid)\t($want)"
    $token | save-atomic (want-file)

    let code = try {
        with-env {TOGGLE_LATEST: $token} {
            (^flock --wait $LOCK_WAIT_S --close --conflict-exit-code $LOCK_BUSY_EXIT (lock-file)
                nu --no-config-file $env.CURRENT_FILE ...$args)
        }
        0
    } catch {|err| $err.exit_code? | default 1 }

    if $code == $LOCK_BUSY_EXIT { notify $label "Still switching" }
    if $code != 0 { exit $code }
}

# Whether a later press replaced this latest-run apply, which then returns unapplied; --settle waits for more presses
# first, so a burst of them costs one apply. False when the verb was called directly.
export def latest-superseded [--settle: duration = 0sec]: nothing -> bool {
    let token = $env.TOGGLE_LATEST?
    if $token == null { return false }
    sleep $settle
    (file-trim (want-file)) != $token
}

# The state the latest press aims at while one applies or waits, else null: a relative press (toggle, the next scale)
# steps from it, not from the state still showing.
export def latest-want []: nothing -> any {
    if (^flock --nonblock (lock-file) true | complete).exit_code == 0 { return null }
    file-trim (want-file) | split row "\t" | get 1?
}

# Whether configs/secrets is unlocked here, by its witness alone (no profile read).
export def secrets-unlocked []: nothing -> bool { secret-is-plaintext $WITNESS }

# An error in the journal, tagged with the calling toggle.
export def toggle-log-err [message: string]: nothing -> nothing {
    with-env {LOG_TAG: ($env.PROCESS_PATH | path basename)} { log-err $message }
}

export def toggle-run [name: string, ...args: string]: nothing -> any {
    ^($TOGGLES_DIR | path join $"toggle-($name).nu") ...$args
}

# A machine without the module has no unit: the toggle is hidden there, not offered and failing.
export def unit-exists [unit: string]: nothing -> bool {
    succeeds systemctl cat $unit
}

# An option's current value, as `dot set --json` reports it.
export def option-value [module: string, key: string]: nothing -> any {
    ^nu --no-config-file $DOT set $module --json | from json | get modules.0.options | where key == $key | get 0.value
}

# The links home-network.nu marked trusted, written by the system layer.
export def trusted-links []: nothing -> list<string> {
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
    state-set $name $"(hyprland-instance) ($value)" --volatile
}

# Also pings the bar, so nothing polls; TOGGLES_QUIET=1 (a combined toggle's parts) drops only the success toast.
export def notify [summary: string, body: string, --critical]: nothing -> nothing {
    shell-call toggles changed ($env.PROCESS_PATH | path basename) | complete | ignore

    if not $critical and $env.TOGGLES_QUIET? == "1" { return }

    let urgency = if $critical { [-u critical] } else { [] }
    ^timeout $IPC_TIMEOUT_S notify-send -a toggles ...$urgency $summary $body | complete | ignore
}

# The one failure toast: "Switch to <target> failed, now <state>: <cause>", target and state where they are known.
export def notify-failed [label: string, cause: string, --to: string, --now: string]: nothing -> nothing {
    let to = if $to != null { $" to ($to)" } else { "" }
    let now = if $now != null { $", now ($now)" } else { "" }
    notify $label $"Switch($to) failed($now): ($cause)" --critical
}

# The element after `current` in the input list, wrapping; the first when `current` is not in it.
export def cycle-next [current: any]: list -> any {
    let list = $in
    let index = $list | enumerate | where item == $current | get index.0? | default (-1)
    $list | get (($index + 1) mod ($list | length))
}

# One line and exit 2 for a state an n-state toggle does not have.
export def state-check [what: string, state: string, states: list<string>]: nothing -> nothing {
    if $state not-in $states { die --misuse $"($what) is one of ($states | str join ', ')" }
}

# The record status.nu, the menu, the bar and settings read; `states` lists the resting value first.
export def status-record [
    label: string, state: string, --text: string, --states: list<string> = [], --available = true
]: nothing -> record {
    {
        name: ($env.PROCESS_PATH | path basename | str replace --regex '^toggle-(.*)\.nu$' '$1')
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
    if $json { $status | to json --raw } else { $status.state }
}

# get/on/off/toggle for a switch, one flip at a time; an on/off closure may return {said: <body>} to replace the toast.
# A switch with `missing` fails a flip with that text while `available` says false, before on or off runs.
export def switch-run [switch: record, action: string, --json]: nothing -> any {
    let available_get = {|| if "available" in $switch { do $switch.available } else { true } }
    let state_get = {|available| if $available and (do $switch.is-on) { "on" } else { "off" } }

    match $action {
        get => {
            let status = try {
                let available = do $available_get
                status-record $switch.label (do $state_get $available) --states [off on] --available=$available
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
    let run = ^nmcli ...$args | complete
    $run | failure-raise nmcli
    $run.stdout
}

# A switch for an nmcli radio; on fails without the hardware, which the soft switch alone would report enabled.
export def radio-switch [label: string, radio: string]: nothing -> record {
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
