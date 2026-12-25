#!/usr/bin/env -S nu --no-config-file
# gamemode's start/end hook: frees the gpu and cpu from local inference and the trmnl timer while a game runs

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib proc.nu) [succeeds]
use ($REPO | path join scripts lib state.nu) [admin]
use ($REPO | path join configs gaming gamemode scripts split-lock-mitigate.nu) [split-lock-detect]

const TRMNL_TIMER = "trmnl-claude.timer"
const VLLM_PROXY = "vllm-proxy.service"
const VLLM_SOCKET = "vllm.socket"
const OLLAMA = "ollama.service"
const OLLAMA_SOCKET = "ollama.socket"
const COMFYUI = "comfyui.service"
const COMFYUI_PROXY = "comfyui-proxy.service"
const COMFYUI_SOCKET = "comfyui.socket"
const SPLIT_LOCK_MITIGATE = "/usr/local/bin/split-lock-mitigate"

# Tmpfs, so a crash mid-game restores nothing after a reboot; vllm's stop spares the gpu level while this mark exists.
def mark [name: string]: nothing -> path { $env.XDG_RUNTIME_DIR | path join toggles $"gamemode-($name)" }

def manager [user: bool]: nothing -> list<string> {
    if $user { [--user --no-ask-password] } else { [--no-ask-password] }
}

# Starts or stops one unit. A refusal is only logged: the hook's later steps still have to run.
def unit-switch [verb: string, unit: string, flags: list<string>]: nothing -> nothing {
    let run = do { ^systemctl ...$flags $verb $unit } | complete
    if $run.exit_code != 0 { print --stderr $"gamemode-hook: ($verb) ($unit) failed: ($run.stderr | str trim)" }
}

# Stops the units, idle sockets included, and records the active ones in mark.
def units-stop [mark: path, units: list<string>, --user]: nothing -> nothing {
    let active = $units | where {|u| succeeds systemctl ...(manager $user) is-active -q $u }
    if ($active | is-empty) { return }
    mkdir ($mark | path dirname)
    $active | str join "\n" | save --force $mark
    # one unit per call: for several, systemctl asks EnqueueUnitJobMany, which systemd's bus policy denies a user
    for u in $units { unit-switch stop $u (manager $user) }
}

# The units units-stop recorded, consuming the mark; none when socket was disabled mid-game, so it stays down.
def units-recorded [mark: path, socket: string, --user]: nothing -> list<string> {
    if not ($mark | path exists) { return [] }
    let units = open --raw $mark | lines | where $it != ""
    rm $mark
    if (succeeds systemctl ...(manager $user) is-enabled -q $socket) { $units } else { [] }
}

# Socket activation only; the next request brings the service back on demand.
def socket-restore [mark: path, socket: string, --user]: nothing -> nothing {
    if (units-recorded $mark $socket --user=$user | is-not-empty) {
        unit-switch start $socket (manager $user)
    }
}

def main []: nothing -> nothing {
    print --stderr "usage: gamemode-hook start|end"
    exit 2
}

def "main start" []: nothing -> nothing {
    if (succeeds systemctl --user is-enabled -q $TRMNL_TIMER) { unit-switch stop $TRMNL_TIMER (manager true) }
    # an idle socket's next request would load the weights onto the gpu mid-game
    units-stop (mark vllm) [$VLLM_SOCKET $VLLM_PROXY]
    units-stop (mark ollama) [$OLLAMA_SOCKET $OLLAMA]
    units-stop (mark comfyui) [$COMFYUI_SOCKET $COMFYUI_PROXY $COMFYUI] --user
    if not (admin) { return }

    if (split-lock-detect) {
        if not (succeeds pkexec $SPLIT_LOCK_MITIGATE off) { print --stderr "gamemode-hook: pkexec refused, split lock mitigation stays on" }
    } else {
        print --stderr "gamemode-hook: split lock mitigation left alone, the cpu has no split_lock_detect"
    }
}

def "main end" []: nothing -> nothing {
    if (succeeds systemctl --user is-enabled -q $TRMNL_TIMER) { unit-switch start $TRMNL_TIMER (manager true) }
    socket-restore (mark ollama) $OLLAMA_SOCKET
    socket-restore (mark comfyui) $COMFYUI_SOCKET --user
    # --no-block: the proxy's start waits minutes for the model, gamemoded kills a hook after 10s
    for u in (units-recorded (mark vllm) $VLLM_SOCKET) { unit-switch start $u [--no-ask-password --no-block] }
    # split lock last: a denied pkexec must not skip the restores above
    if (admin) and (split-lock-detect) and not (succeeds pkexec $SPLIT_LOCK_MITIGATE on) {
        print --stderr "gamemode-hook: pkexec refused, split lock mitigation stays off until a reboot"
    }
}
