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
# A flip killed mid-run leaves its lock behind; a system apply (trust network) can run this long.
const LOCK_STALE = 5min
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

# Reruns the calling script with `args` under a flock, for an n-state toggle; a press meanwhile exits 75, never queued.
export def exclusive-run [label: string, ...args: string]: nothing -> nothing {
    let lock = state-file $"($env.CURRENT_FILE | path basename).flock" --volatile
    let code = try {
        ^flock --nonblock --conflict-exit-code $LOCK_BUSY_EXIT $lock nu --no-config-file $env.CURRENT_FILE ...$args
        0
    } catch {|err| $err.exit_code? | default 1 }

    if $code == $LOCK_BUSY_EXIT { notify $label "Still switching" }
    if $code != 0 { exit $code }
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

# Taken by creating the dir, which fails when it exists (nushell's own mkdir does not); a stale one is taken over.
def lock-take [lock: path]: nothing -> bool {
    # the holder may drop it between the check and the stat: gone counts as not stale
    let age = try { (date now) - (ls --directory $lock | get 0.modified) } catch { 0sec }

    if $age > $LOCK_STALE { rm --force --recursive $lock }

    succeeds mkdir $lock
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
            let lock = state-file $"($env.PROCESS_PATH | path basename).lock" --volatile

            if not (lock-take $lock) {
                notify $switch.label "Still switching"
                return
            }

            let fail = {|cause, to|
                rm --force --recursive $lock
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
                rm --force --recursive $lock
                notify $switch.label $"Already ($action)"
                return
            }

            let action = if $action != toggle { $action } else if $current == on { "off" } else { "on" }
            if "missing" in $switch and not (do $available_get) { do $fail $switch.missing $action }
            let result = try { do ($switch | get $action) } catch {|err| do $fail $err.msg $action }
            rm --force --recursive $lock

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
