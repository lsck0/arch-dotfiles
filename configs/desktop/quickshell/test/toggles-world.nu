# The toggles the bar's network panel, focus mode, the power selector, glass and night light run, walked through their
# state machines in bwrap sandboxes for desktop.test.nu: every system command is a stub over a fake world (NM, rfkill,
# units, tlp, links, the bar), /run, /sys/class/net and /sys/class/bluetooth are fakes, the root helper runs from its
# source through a pkexec stub, and no real bus, network or home is reachable, so nothing on the machine flips. Each
# group of cases gets a world of its own and they run side by side; each step checks the toggle's `get --json`, the
# world and the toasts.

use std/assert
use ../../../core/wallust/scripts/palette.nu [opacity-boost]
# nu's mkdir sets the umask to 0 and back: the worlds are built side by side, so their dirs come from ^mkdir
use ../../../../scripts/lib/state.nu [dir-create]

const TOGGLES = path self ../../../../scripts/toggles
const REPO = path self ../../../..
const HELPER = path self ../../../core/toggles/scripts/toggle-root.nu
const DOT = path self ../../../../scripts/dot.nu
const GRADING = path self ../../color-grading/scripts/color-grading.py
const MAC = "aa:bb:cc:00:11:22"
# an upper bound on the lock holder taking the lock, never a wait
const LOCK_TAKEN_WAIT_MAX = 10sec
const LOCK_POLL = 10ms

# Sourced by every stub: logs the call, then fails it when WORLD/fail/<name> holds "<regex>\t<exit>\t<stderr>" (exit
# "hang" sleeps instead) and the argv matches.
const STUB_COMMON = '
name=${0##*/}
printf "%s %s\n" "$name" "$*" >> "$WORLD/calls"
if [ -f "$WORLD/fail/$name" ]; then
  IFS="	" read -r pat code msg < "$WORLD/fail/$name"
  if printf "%s" "$*" | grep -Eq -- "$pat"; then
    [ "$code" = hang ] && exec sleep 60
    [ -n "$msg" ] && printf "%s\n" "$msg" >&2
    exit "$code"
  fi
fi
W=$WORLD
'

const STUBS = {
    nmcli: '
net=$(cat $W/networking)
rf() { sed -n "s/^$1 //p" $W/rfkill; }
devs() {
  while IFS=: read -r d t s; do
    [ -z "$d" ] && continue
    if [ "$net" = disabled ]; then s=unmanaged
    elif [ "$t" = wifi ] && [ "$(rf wlan)" = blocked ]; then s=unavailable; fi
    echo "$d:$t:$s"
  done < $W/devices
}
case "$*" in
  networking) echo "$net" ;;
  "networking on") echo enabled > $W/networking ;;
  "networking off") echo disabled > $W/networking ;;
  "-t -f TYPE device") devs | cut -d: -f2 ;;
  "-t -f DEVICE,TYPE,STATE device") devs ;;
  "-t -f DEVICE,STATE device") devs | cut -d: -f1,3 ;;
  "-t -f WIFI-HW,WIFI radio") s=disabled; [ "$(rf wlan)" = unblocked ] && s=enabled; echo "$(cat $W/wifi-hw):$s" ;;
  "-t -f WIFI-HW radio") cat $W/wifi-hw ;;
  "-t -f WWAN-HW,WWAN radio") echo missing:disabled ;;
  "-t -f WWAN-HW radio") echo missing ;;
  "radio wifi on") sed -i "s/^wlan .*/wlan unblocked/" $W/rfkill ;;
  "radio wifi off") sed -i "s/^wlan .*/wlan blocked/" $W/rfkill ;;
  "device connect "*) sed -i "s/^$3:\([^:]*\):.*/$3:\1:connected/" $W/devices ;;
  "device disconnect "*) sed -i "s/^$3:\([^:]*\):.*/$3:\1:disconnected/" $W/devices ;;
  "-g GENERAL.CON-UUID device show "*) echo 00000000-0000-0000-0000-000000000001 ;;
  "-g connection.type connection show "*) cat $W/con-type ;;
  "-g ipv6.method connection show "*) echo disabled ;;
  "-g 802-11-wireless.ssid connection show "*) echo hotspot ;;
  "--escape no -g 802-11-wireless.ssid,802-11-wireless-security.key-mgmt connection show "*) cat $W/con-keyed ;;
  "connection modify "*) ;;
  # the rejoin: the dispatcher trusts the link when its gateway or its ssid is on a list, and drops it otherwise
  "connection up "*)
    { grep -qix "$(cat $W/gateway-mac)" /etc/NetworkManager/trusted-gateways 2>/dev/null \
      || { [ -s $W/con-keyed ] && grep -qxF "$(head -n1 $W/con-keyed)" /etc/NetworkManager/trusted-wifi 2>/dev/null; }; } \
      && echo enp16s0 > /run/trusted-network || rm -f /run/trusted-network ;;
  *) echo "nmcli stub: unhandled $*" >&2; exit 64 ;;
esac'
    rfkill: '
case "$*" in
  "-rno TYPE,SOFT") cat $W/rfkill ;;
  "block all") sed -i "s/ .*/ blocked/" $W/rfkill ;;
  "unblock "*) sed -i "s/^$2 .*/$2 unblocked/" $W/rfkill ;;
  *) echo "rfkill stub: unhandled $*" >&2; exit 64 ;;
esac'
    systemctl: '
scope=system; args=""
for a in "$@"; do case $a in --user) scope=user ;; --quiet|--no-ask-password|--plain|--no-legend|--now) ;; *) args="$args $a" ;; esac; done
set -- $args
dir=$W/units/$scope; mkdir -p $dir
verb=$1; shift
case $verb in
  is-active) [ -e "$dir/$1" ] ;;
  cat) grep -qx "$1" $W/known-units ;;
  start|enable) for u; do touch "$dir/$u"; done ;;
  stop|disable) for u; do rm -f "$dir/$u"; done ;;
  list-jobs) ;;
  list-units) eval "pat=\${$#}"; for u in $(ls $dir); do case $u in $pat) echo "$u loaded active waiting x" ;; esac; done ;;
  *) echo "systemctl stub: unhandled $verb $*" >&2; exit 64 ;;
esac'
    systemd-run: '
for a in "$@"; do case $a in --unit=*) mkdir -p $W/units/user; touch "$W/units/user/${a#--unit=}" ;; esac; done'
    pkexec: '
[ "$1" = /usr/local/bin/toggle-root ] || { echo "pkexec stub: not the helper: $1" >&2; exit 127; }
shift
PKEXEC_UID=$(/usr/bin/id -u) exec /usr/bin/nu --no-config-file "$HELPER" "$@"'
    nft: '
[ "$*" = "destroy table inet fw" ] || { echo "nft stub: unhandled $*" >&2; exit 64; }
'
    tlp: '
case $1 in
  performance) c=0 ;; balanced) c=1 ;; power-saver) c=2 ;;
  start) c=1 ;;
  fullcharge) echo 100 > /sys/class/power_supply/BAT0/charge_control_end_threshold; exit 0 ;;
  setcharge) echo 80 > /sys/class/power_supply/BAT0/charge_control_end_threshold; exit 0 ;;
  *) exit 64 ;;
esac
mkdir -p /run/tlp; echo "$c 1" > /run/tlp/last_pwr'
    wg: ''
    wg-quick: '
case $1 in
  up)
    if [ -e $W/wg-hold ]; then touch $W/wg-raising; while [ -e $W/wg-hold ]; do sleep 0.05; done; fi
    mkdir -p /sys/class/net/$2 ;;
  down) rmdir /sys/class/net/$2 ;; esac'
    protonvpn: '
case $1 in
  connect)
    # a dial in flight: it says so, then waits for the go
    if [ -e $W/proton-hold ]; then touch $W/proton-dialing; while [ -e $W/proton-hold ]; do sleep 0.05; done; fi
    mkdir -p /sys/class/net/proton0; echo Connected ;;
  disconnect) rmdir /sys/class/net/proton0 2>/dev/null; [ ! -e $W/proton-offline ] || exit 1; echo Disconnected ;;
esac'
    nm-online: ''
    bluetoothctl: '
case "$*" in
  show) p=$(cat $W/bt-power); grep -qx "bluetooth blocked" $W/rfkill && p=no; printf "Controller 00:00:00:00:00:01\n\tPowered: %s\n" "$p" ;;
  "power on") if grep -qx "bluetooth blocked" $W/rfkill; then echo "Failed to set power on: org.bluez.Error.Blocked"; exit 1; fi
    echo yes > $W/bt-power ;;
  "power off") echo no > $W/bt-power ;;
esac'
    quickshell: '
case "$5 $6" in
  "toggles changed") echo "$7" >> $W/events ;;
  "notifications isDnd") cat $W/dnd ;;
  "notifications setDnd"|"notifications setFocusDnd")
    if [ "$7" = true ]; then touch $W/dnd-by-$6; elif [ $6 = setDnd ]; then rm -f $W/dnd-by-*; else rm -f $W/dnd-by-$6; fi
    ls $W | grep -q ^dnd-by- && echo on > $W/dnd || echo off > $W/dnd
    cat $W/dnd ;;
  *) echo "$5 $6" >> $W/shell-calls ;;
esac'
    notify-send: '
u=normal
while [ $# -gt 2 ]; do case $1 in -u) u=$2; shift 2 ;; -a) shift 2 ;; *) break ;; esac; done
printf "%s\t%s\t%s\n" "$u" "$1" "$2" >> $W/toasts'
    ip: '
case "$*" in
  "-j -4 route show default") if [ "$(cat $W/networking)" = enabled ]; then cat $W/routes.json; else echo "[]"; fi ;;
  "-j neigh show "*) cat $W/neigh.json ;;
  *) echo "ip stub: unhandled $*" >&2; exit 64 ;;
esac'
    id: '
if [ "$1" = -nG ]; then echo "$(/usr/bin/id -un) wheel"; else exec /usr/bin/id "$@"; fi'
    busctl: 'echo "b false"'
    hyprctl: ''
    color-grading: '
case "$*" in
  "get nightlight") cat $W/nightlight 2>/dev/null || echo off ;;
  "set nightlight "*) echo $3 > $W/nightlight ;;
  status)
    presets="{\"name\":\"off\",\"label\":\"Off\"},{\"name\":\"warm-contrast\",\"label\":\"Warm contrast\"}"
    presets="$presets,{\"name\":\"grayscale\",\"label\":\"Grayscale\"}"
    printf "{\"preset\":\"%s\",\"default\":\"warm-contrast\",\"presets\":[%s]}\n" "$(cat $W/preset)" "$presets" ;;
  "set preset "*) echo $3 > $W/preset ;;
esac'
}

# dot set/apply as trust-network calls them: the option lives in the world, a write leaves the system part pending.
const DOT_STUB = '
const THEMES = path self ../themes
const WALLPAPERS = path self ../wallpapers
def main [] {}
# as dot theme does it: the newest request wins, its wallpaper is linked at once and its colours come later, here once
# `theme-go` is there
def "main theme" [pick: string, --sync] {
    let wal = $env.XDG_CACHE_HOME | path join wal
    let theme = $THEMES | path join $"($pick).json"
    let named = $theme | path exists
    let wallpaper = if $named { $WALLPAPERS | path join (open $theme).wallpaper } else { $pick }
    $pick | save --force ($env.WORLD | path join theme-request)
    ^ln -sfn $wallpaper ($wal | path join wallpaper)
    while not ($env.WORLD | path join theme-go | path exists) { sleep 20ms }
    if (open --raw ($env.WORLD | path join theme-request)) != $pick { return }
    ^cp (if $named { $theme } else { $env.WORLD | path join mine.json }) ($wal | path join colors.json)
    (if $named { $pick } else { "pywal" }) | save --force ($wal | path join nvim_theme)
}
def "main set" [...args: string, --json, --machine, --no-system, --default] {
    let option = $env.WORLD | path join option.nuon
    if $json {
        {modules: [{options: [{key: trusted_gateways, value: (open $option)} {key: monitors, value: (open $option)}]}]} | to json --raw | print
        return
    }
    $"dot set ($args | str join (char space))\n" | save --append ($env.WORLD | path join calls)
    $args.1 | from nuon | save --force $option
    exit 3
}
def "main apply" [...args: string, --system] {
    "dot apply --system\n" | save --append ($env.WORLD | path join calls)
    exit 3
}'

# cuts only the hanging call short: a slow machine still gets the whole timeout of every other
const TIMEOUT_STUB = '
case "$*" in *"power off") shift; set -- 0.2 "$@" ;; esac
exec /usr/bin/timeout "$@"'

def world [w: path, ...parts: string]: nothing -> path {
    assert ($w | str starts-with "/") $"world: ($w) is relative, the stubs run in another directory"
    $w | path join world ...$parts
}

def put [w: path, file: string, text: string]: nothing -> nothing {
    assert (world $w $file | path exists) $"put: world-init made no ($file), no stub reads it"
    $text | save --force (world $w $file)
}

def peek [w: path, file: string]: nothing -> string {
    let f = world $w $file
    if ($f | path exists) { open --raw $f | str trim } else { "" }
}

def runtime [w: path]: nothing -> path { $w | path join run user (^id -u | str trim) }

def stub-write [path: path, body: string]: nothing -> nothing {
    assert ($path | path dirname | path exists) $"stub-write: no bin dir for ($path)"
    assert (not ($body | str trim | str starts-with "#!")) $"stub-write: ($path) runs under sh, its own shebang is a comment"
    $"#!/bin/sh\n($STUB_COMMON)($body)\n" | save --force $path
    ^chmod +x $path
}

# A machine on its home-less wired link: networking on, wifi and bluetooth radios unblocked, the default firewall.
export def world-init [w: path]: nothing -> nothing {
    assert (($w | path type) == dir) $"world-init: no dir ($w)"
    let helper = open --raw $HELPER
    assert ($helper | str contains "@APPROVAL_DIR@") "world-init: the helper would keep its approvals outside the world"
    assert ($helper | str contains "@APPROVAL_MINUTES@") "world-init: the helper takes its minutes from elsewhere"
    let files = {
        home/.config/dotfiles/profile.nuon: "{capabilities: [secrets]}"
        etc-dotfiles/platform: "luca-pc\n"
        etc-wg/wg0.conf: ""
        net/enp16s0/address: "02:00:00:00:00:01\n"
        net/enp16s0/statistics/rx_bytes: "1000\n"
        net/enp16s0/statistics/tx_bytes: "1000\n"
        power/BAT0/charge_control_end_threshold: "80\n"
        world/networking: enabled
        world/rfkill: "wlan unblocked\nbluetooth unblocked\n"
        world/devices: "enp16s0:ethernet:connected\nwlan0:wifi:disconnected\n"
        world/wifi-hw: enabled
        world/known-units: ([tor-router.service portmaster.service fw-inbound.service fw-lockdown.service bluetooth.service] | str join "\n")
        world/routes.json: '[{"dst":"default","gateway":"192.0.2.1","dev":"enp16s0","metric":100}]'
        world/neigh.json: $'[{"dst":"192.0.2.1","dev":"enp16s0","lladdr":"($MAC | str uppercase)","state":["REACHABLE"]}]'
        world/dnd: off
        world/preset: off
        world/bt-power: yes
        world/option.nuon: "[]"
        world/con-type: "802-3-ethernet"
        world/con-keyed: ""
        world/gateway-mac: $MAC
        dot.nu: $DOT_STUB
        toggle-root.nu: ($helper | str replace "@APPROVAL_DIR@" "/run/toggle-auth" | str replace "@APPROVAL_MINUTES@" "5")
    }

    for f in ($files | transpose path text) {
        let path = $w | path join $f.path
        dir-create ($path | path dirname)
        $f.text | save --force $path
    }

    dir-create (runtime $w) (world $w fail) (world $w units system) (world $w units user) ($w | path join bin)
    dir-create ($w | path join dispatcher) ($w | path join nm dispatcher.d)
    dir-create ($w | path join bt hci0) ($w | path join net enp16s0 device) ($w | path join net wlan0 device)
    dir-create ($w | path join home .cache) ($w | path join home .local state) ($w | path join secrets)

    for u in [fw-inbound.service portmaster.service bluetooth.service] { touch (world $w units system $u) }
    for s in ($STUBS | transpose name body) { stub-write ($w | path join bin $s.name) $s.body }
}

# Runs argv in the sandbox: the home hidden, the repo read-only with dot.nu and color-grading.py stubbed and the
# secrets swapped for the world's (empty: locked), the fakes over /run and /sys, no network, a clean environment.
def --wrapped sb [w: path, ...argv: string]: nothing -> record {
    assert ($argv | is-not-empty) "sb: nothing to run"
    assert (not ($w | str starts-with $"($nu.home-dir)/")) $"sb: the sandbox hides the home, and ($w) with it"
    assert ($w | path join dot.nu | path exists) $"sb: no stub for dot.nu in ($w), the real one would run"
    let home = $w | path join home
    (^bwrap --dev-bind / / --tmpfs $nu.home-dir --ro-bind $REPO $REPO
        --ro-bind ($w | path join dot.nu) $DOT --ro-bind ($w | path join bin color-grading) $GRADING
        --bind ($w | path join secrets) ($REPO | path join configs secrets)
        --bind ($w | path join run) /run --bind ($w | path join net) /sys/class/net --bind ($w | path join bt) /sys/class/bluetooth
        --bind ($w | path join power) /sys/class/power_supply
        --bind ($w | path join etc-dotfiles) /etc/dotfiles --bind ($w | path join etc-wg) /etc/wireguard
        --bind ($w | path join nm) /etc/NetworkManager
        --bind ($w | path join dispatcher) /etc/NetworkManager/dispatcher.d
        --proc /proc --unshare-user --unshare-pid --unshare-ipc --unshare-net --die-with-parent --clearenv
        --setenv PATH $"($w | path join bin):/usr/bin" --setenv HOME $home --setenv LANG C.UTF-8
        --setenv XDG_CONFIG_HOME ($home | path join .config) --setenv XDG_CACHE_HOME ($home | path join .cache)
        --setenv XDG_STATE_HOME ($home | path join .local state) --setenv XDG_RUNTIME_DIR $"/run/user/(^id -u | str trim)"
        --setenv WORLD ($w | path join world) --setenv HELPER ($w | path join toggle-root.nu)
        ...$argv) | complete
}

export def --wrapped toggle [w: path, name: string, ...args: string]: nothing -> record {
    assert ($TOGGLES | path join $"toggle-($name).nu" | path exists) $"toggle: no toggle-($name).nu"
    sb $w ($TOGGLES | path join $"toggle-($name).nu") ...$args
}

def rec [w: path, name: string]: nothing -> record {
    let r = toggle $w $name get --json
    try { $r.stdout | from json } catch { {state: $"unparsed: ($r.stdout)($r.stderr)", available: null, on: null} }
}

# A soft check: the mismatch is recorded with both sides and the run goes on.
def expect [w: path, what: string, got: any, want: any]: nothing -> nothing {
    assert ($what != "") "expect: a mismatch without a name"
    if $got != $want {
        $"($what): got ($got | to nuon), want ($want | to nuon)\n" | save --append ($w | path join failures)
    }
}

# Runs the toggle and checks that it succeeded and its state is now want.
def switched [w: path, want: string, name: string, ...args: string]: nothing -> nothing {
    let what = [$name ...$args] | str join " "
    expect $w $"($what) exit" (toggle $w $name ...$args).exit_code 0
    expect $w $what (rec $w $name).state $want
}

# What the stubs appended to a world file since the last take: the toasts, the bar's events.
def take [w: path, file: string]: nothing -> list<string> {
    let f = world $w $file
    let lines = if ($f | path exists) { open --raw $f | lines } else { [] }
    rm --force $f
    $lines
}

def inject [w: path, command: string, pattern: string, code: string, message: string = ""]: nothing -> nothing {
    assert ($"($pattern)($message)" !~ '[\t\n]') $"inject: the stub splits its file at tabs and lines: ($pattern | to nuon)"
    assert ($code =~ '^(hang|[1-9]\d*)$') $"inject: ($code) is no failure"
    # color-grading.py is its stub mounted over the script
    assert ($w | path join bin ($command | path parse).stem | path exists) $"inject: ($command) is no stub, it would not fail"
    $"($pattern)\t($code)\t($message)\n" | save --force (world $w fail $command)
}

def heal [w: path, command: string]: nothing -> nothing {
    assert (world $w fail $command | path exists) $"heal: ($command) was not broken"
    rm --force (world $w fail $command)
}

# The toggle run while command's calls matching pattern fail with code and message, healed after: its exit code and
# the toasts it left.
def failing [w: path, command: string, pattern: string, code: string, message: string, name: string, ...args: string]: nothing -> list<any> {
    inject $w $command $pattern $code $message
    let r = toggle $w $name ...$args
    heal $w $command
    [$r.exit_code (take $w toasts)]
}

# What a reboot resets: /run (the runtime dir, tlp's record), links made at runtime, user units; NM's networking
# state and rfkill's blocks are restored by their services, units enabled stay.
def reboot [w: path]: nothing -> nothing {
    rm --recursive --force ($w | path join run)
    dir-create (runtime $w)
    for l in [wg0 proton0] { rm --force --recursive ($w | path join net $l) }
    rm --force --recursive (world $w units user)
    dir-create (world $w units user)
    rm --force (world $w units system tor-router.service)
    assert (ls (runtime $w) | is-empty) $"reboot: (runtime $w) kept something"
    assert (not ($w | path join net wg0 | path exists)) "reboot: wg0 is still up"
}

def unit-up [w: path, unit: string, --user]: nothing -> bool {
    assert ($unit =~ '\.(service|socket)$') $"unit-up: the stubs name a unit in full, ($unit) is never up"
    world $w units (if $user { "user" } else { "system" }) $unit | path exists
}

def state-file [w: path, name: string]: nothing -> path { $w | path join home .local state toggles $name }

# Returns once ready answers true, or fails past LOCK_TAKEN_WAIT_MAX.
def await [what: string, ready: closure]: nothing -> nothing {
    let deadline = (date now) + $LOCK_TAKEN_WAIT_MAX
    while not (do $ready) {
        if (date now) > $deadline { error make {msg: $"($what) not within ($LOCK_TAKEN_WAIT_MAX)"} }
        sleep $LOCK_POLL
    }
}

# Returns once another process holds the flock on file.
def lock-taken [file: path]: nothing -> nothing {
    await $"($file) taken" { (^flock --nonblock $file true | complete).exit_code != 0 }
}

# Holds toggle-<name>.nu's flock from another process, as a flip in flight does; returns the holder's job id.
def lock-hold [w: path, name: string]: nothing -> int {
    let lock = runtime $w | path join toggles $"toggle-($name).nu.flock"
    dir-create ($lock | path dirname)
    # the sleep dies with its flock, so a kill of the job touches no other run's holder
    let holder = job spawn { ^flock --close $lock setpriv --pdeathsig KILL sleep 29.25 }
    lock-taken $lock
    assert ($holder in (job list).id) $"lock-hold: ($lock) is held by someone else"
    $holder
}

# Presses toggle-<name>.nu `presses` times while a flip in flight holds its flock, each press after the one before
# stored its wish; returns once the flip is done and every press with it.
def burst [w: path, name: string, presses: int, ...args: string]: nothing -> nothing {
    assert ($presses > 1) $"burst: ($presses) presses never meet"
    let want = runtime $w | path join toggles $"toggle-($name).nu.want"
    let wish = {|| if ($want | path exists) { open --raw $want } else { "" } }
    let done = $w | path join $"burst-($name)"
    rm --recursive --force $done
    dir-create $done

    let holder = lock-hold $w $name
    for press in 1..$presses {
        let before = do $wish
        job spawn { toggle $w $name ...$args | ignore; touch ($done | path join ($press | into string)) }
        await $"($name) press ($press) stored" { (do $wish) != $before }
    }
    job kill $holder
    await $"($name) burst done" { (ls $done | length) == $presses }
}

def vpn-tor-cases [w: path]: nothing -> nothing {
    assert (not (world $w units system tor-router.service | path exists)) "vpn-tor-cases: tor-router runs, there is no case without it"
    touch (world $w units system tor-router.service)
    assert equal (toggle $w vpn on).exit_code 0 "vpn-tor-cases: vpn on"
    expect $w "vpn on behind tor-router: a new source port" (peek $w calls | lines | where $it starts-with "wg set") ["wg set wg0 listen-port 0"]
    expect $w "vpn on behind tor-router: after wg-quick" (peek $w calls | lines | where $it =~ '^wg(-quick)? ' | first) "wg-quick up wg0"
    take $w calls | ignore
    assert equal (toggle $w vpn off).exit_code 0 "vpn-tor-cases: vpn off"
    expect $w "vpn off leaves the port alone" (take $w calls | any { $in starts-with "wg set" }) false
}

def route-cases [w: path]: nothing -> nothing {
    expect $w "route starts direct" (rec $w route | select state on available) {state: direct, on: false, available: true}
    # wg0 up before offline: offline takes it down and leaving brings it back
    assert equal (toggle $w vpn on).exit_code 0 "route-cases: vpn on"
    expect $w "vpn on" (rec $w vpn).state on
    assert equal (take $w toasts) ["normal\tHomelab VPN\tTurned on"] "route-cases: vpn on"
    # no tor-router, no redirect to dodge: wg0 keeps its source port
    expect $w "vpn on without tor keeps the port" (peek $w calls | lines | any { $in starts-with "wg set" }) false
    take $w events | ignore

    switched $w offline route set offline
    expect $w "offline networking" (peek $w networking) disabled
    expect $w "offline radios blocked" (peek $w rfkill) "wlan blocked\nbluetooth blocked"
    expect $w "offline wg0 down" ($w | path join net wg0 | path exists) false
    expect $w "offline record" (open --raw (state-file $w offline-rfkill) | lines) [wlan bluetooth]
    expect $w "offline vpn record" (open --raw (state-file $w offline-vpn) | str trim) on
    expect $w "offline toast" (take $w toasts | last) "normal\tRoute\tOffline"
    expect $w "offline pings the bar" ("toggle-route.nu" in (take $w events)) true

    # headphones while offline: a radio unblocked keeps the route offline
    switched $w on bluetooth on
    expect $w "offline survives bluetooth" (rec $w route).state offline

    reboot $w
    expect $w "offline survives a reboot" (rec $w route).state offline
    expect $w "offline record survives a reboot" (state-file $w offline-rfkill | path exists) true

    assert equal (take $w toasts) ["normal\tBluetooth\tTurned on"] "route-cases: only bluetooth switched while offline"
    switched $w direct route set direct
    expect $w "radios restored" (peek $w rfkill) "wlan unblocked\nbluetooth unblocked"
    expect $w "networking on" (peek $w networking) enabled
    expect $w "wg0 back" ($w | path join net wg0 | path exists) true
    expect $w "records gone" ([offline-rfkill offline-vpn] | each { state-file $w $in | path exists }) [false false]
    expect $w "direct toast" (take $w toasts) ["normal\tRoute\tDirect"]
    assert equal (toggle $w vpn off).exit_code 0 "route-cases: vpn off"

    # networking turned on outside the switch: the record still lifts its blocks on the next switch
    assert equal (toggle $w route set offline).exit_code 0 "route-cases: route set offline"
    put $w networking enabled
    expect $w "networking on outside: not offline" (rec $w route).state direct
    assert equal (toggle $w route set tor).exit_code 0 "route-cases: route set tor"
    expect $w "outside on: record lifted" (peek $w rfkill) "wlan unblocked\nbluetooth unblocked"
    expect $w "outside on: record gone" (state-file $w offline-rfkill | path exists) false
    assert equal (toggle $w route set direct).exit_code 0 "route-cases: route set direct"
    # the same, picking the route already shown
    assert equal (toggle $w route set offline).exit_code 0 "route-cases: route set offline"
    put $w networking enabled
    assert equal (toggle $w route set direct).exit_code 0 "route-cases: route set direct"
    expect $w "outside on, same route: record lifted" (peek $w rfkill) "wlan unblocked\nbluetooth unblocked"
    expect $w "outside on, same route: record gone" (state-file $w offline-rfkill | path exists) false

    # tor: the helper starts it unmarked; a dispatcher's marker is dropped
    touch ($w | path join run persona-tor)
    assert equal (take $w toasts) [
        "normal\tHomelab VPN\tTurned off" "normal\tRoute\tOffline" "normal\tRoute\tTor" "normal\tRoute\tDirect"
        "normal\tRoute\tOffline" "normal\tRoute\tDirect"
    ] "route-cases: networking turned on outside"
    switched $w tor route set tor
    expect $w "tor unit" (unit-up $w tor-router.service) true
    expect $w "tor marker dropped" ($w | path join run persona-tor | path exists) false
    # proton over a user's tor: tor stops once proton0 is up, portmaster with it (no pre-up dispatcher here)
    switched $w proton route set proton
    expect $w "proton: tor stopped" (unit-up $w tor-router.service) false
    expect $w "proton: portmaster stopped" (unit-up $w portmaster.service) false
    expect $w "proton toasts" (take $w toasts) ["normal\tRoute\tTor" "normal\tRoute\tProtonVPN"]
    let r = toggle $w route set direct
    expect $w "proton off" [$r.exit_code (rec $w route).state ($w | path join net proton0 | path exists)] [0 direct false]
    touch (world $w units system portmaster.service)

    # a dispatcher's tor (marked) stays for the dispatcher to stop
    assert equal (toggle $w route set tor).exit_code 0 "route-cases: route set tor"
    touch ($w | path join run persona-tor)
    assert equal (toggle $w route set proton).exit_code 0 "route-cases: route set proton"
    expect $w "dispatcher tor kept" (unit-up $w tor-router.service) true
    assert equal (toggle $w route set direct).exit_code 0 "route-cases: route set direct"
    expect $w "direct stops tor" (unit-up $w tor-router.service) false
    touch (world $w units system portmaster.service)
    assert equal (take $w toasts) [
        "normal\tRoute\tDirect" "normal\tRoute\tTor" "normal\tRoute\tProtonVPN" "normal\tRoute\tDirect"
    ] "route-cases: a dispatcher's tor"
}

def route-failure-cases [w: path]: nothing -> nothing {
    # failures roll back to the state before and say so
    let r = failing $w protonvpn '^connect' 1 "Connection failed: no server" route set proton
    let toast = "critical\tRoute\tSwitch to ProtonVPN failed, now Direct: connect failed"
    expect $w "proton failure" [$r.0 ($r.1 | last | str starts-with $toast)] [1 true]
    expect $w "proton failure: route stays" (rec $w route).state direct
    touch (world $w units system portmaster.service)
    let r = failing $w protonvpn '^config set kill-switch' 1 "settings.json is read-only" route set proton
    let toast = "critical\tRoute\tSwitch to ProtonVPN failed, now Direct: kill switch not set: settings.json is read-only"
    expect $w "kill switch failure" [$r.0 ($r.1 | last)] [1 $toast]
    expect $w "kill switch failure: no connect" [(rec $w route).state ($w | path join net proton0 | path exists)] [direct false]
    touch (world $w units system portmaster.service)

    let r = failing $w pkexec 'tor-start' 126 "Error executing command as another user: Request dismissed" route set tor
    expect $w "tor cancelled" [$r.0 ($r.1 | last)] [1 "critical\tRoute\tSwitch to Tor failed, now Direct: authorization cancelled"]
    expect $w "tor cancelled: route stays" (rec $w route).state direct

    # a second press while one switch runs is reported, never queued
    let holder = lock-hold $w route
    let r = toggle $w route set tor
    expect $w "busy exit" $r.exit_code 75
    expect $w "busy toast" (take $w toasts) ["normal\tRoute\tStill switching"]
    expect $w "busy: route stays" (rec $w route).state direct
    job kill $holder

    # a press for the route already in effect (the bar's state was stale) still reports back
    let r = toggle $w route set direct
    expect $w "same route" [$r.exit_code (take $w events | last) (take $w toasts)] [0 toggle-route.nu ["normal\tRoute\tDirect"]]

    expect $w "toggle never cycles into offline" (["direct" "proton" "tor"] | each {|from|
        assert equal (toggle $w route set $from).exit_code 0 $"route-failure-cases: route set ($from)"
        assert equal (toggle $w route toggle).exit_code 0 "route-failure-cases: route toggle"
        let to = (rec $w route).state
        if $to == offline { toggle $w route set direct | ignore }
        $to
    }) [proton tor direct]
    assert equal (toggle $w route set direct).exit_code 0 "route-failure-cases: route set direct"
    # no persona dispatcher here to restore it
    touch (world $w units system portmaster.service)
    assert equal (take $w toasts) [
        "normal\tRoute\tDirect" "normal\tRoute\tProtonVPN" "normal\tRoute\tProtonVPN" "normal\tRoute\tTor"
        "normal\tRoute\tTor" "normal\tRoute\tDirect" "normal\tRoute\tDirect"
    ] "route-failure-cases: one toast a press"
}

def focus-cases [w: path]: nothing -> nothing {
    switched $w on focus on
    expect $w "focus: dnd" (peek $w dnd) on
    expect $w "focus: keep-awake" (unit-up $w toggle-keep-awake.service --user) true
    expect $w "focus: nightlight" (peek $w nightlight) on
    expect $w "focus: grading" (peek $w preset) grayscale
    expect $w "focus toast" (take $w toasts) ["normal\tFocus mode\tTurned on"]

    reboot $w
    expect $w "focus survives a reboot" (rec $w focus).state on
    expect $w "reboot reset keep-awake" (rec $w keep-awake).state off
    let r = toggle $w focus reapply
    expect $w "reapply exit" $r.exit_code 0
    expect $w "reapply keep-awake" (rec $w keep-awake).state on
    expect $w "reapply nightlight" (rec $w nightlight).state on
    expect $w "reapply is quiet" (take $w toasts) []

    switched $w off focus off
    expect $w "focus off parts" ([dnd keep-awake nightlight] | each {|t| (rec $w $t).state }) [off off off]
    expect $w "focus off grading" (peek $w preset) off
    expect $w "reapply after off does nothing" [(toggle $w focus reapply).exit_code (rec $w keep-awake).state] [0 off]

    # a dnd I turn on during focus is mine: it stays, with focus' own hold gone
    switched $w on focus on
    assert equal (toggle $w dnd off).exit_code 0 "focus-cases: dnd off"
    assert equal (toggle $w dnd on).exit_code 0 "focus-cases: dnd on"
    switched $w off focus off
    expect $w "focus off leaves my dnd" (peek $w dnd) on
    assert equal (toggle $w dnd off).exit_code 0 "focus-cases: dnd off again"

    # a focus from before the hold turned my own dnd on, and says so in its record
    switched $w on focus on
    [[name state]; [dnd off] [nightlight off] [color-grading off]] | to nuon | save --force (state-file $w focus-previous)
    for owner in [setFocusDnd setDnd] { sb $w quickshell - - - notifications $owner ($owner == setDnd | into string) | ignore }
    switched $w off focus off
    expect $w "focus off ends an older focus' dnd" (peek $w dnd) off

    # a part on before focus stays on after it, and reapply leaves it to its owner
    assert equal (toggle $w keep-awake on).exit_code 0 "focus-cases: keep-awake on"
    assert equal (toggle $w focus on).exit_code 0 "focus-cases: focus on"
    reboot $w
    assert equal (toggle $w focus reapply).exit_code 0 "focus-cases: focus reapply"
    expect $w "own keep-awake not reapplied" (rec $w keep-awake).state off
    assert equal (toggle $w focus off).exit_code 0 "focus-cases: focus off"
}

def focus-stuck-cases [w: path]: nothing -> nothing {
    # a part that cannot be turned off keeps focus on and its record for the next try
    assert equal (toggle $w focus on).exit_code 0 "focus-stuck-cases: focus on"
    let r = failing $w color-grading.py '^set nightlight off' 1 "hyprsunset: no socket" focus off
    expect $w "stuck part" [$r.0 ($r.1 | last | str starts-with "critical\tFocus mode\tSwitch to off failed")] [1 true]
    expect $w "stuck part keeps focus on" (rec $w focus).state on
    assert equal (toggle $w focus off).exit_code 0 "focus-stuck-cases: focus off"
    expect $w "retry clears focus" (rec $w focus).state off
    assert equal (take $w toasts) ["normal\tFocus mode\tTurned off"] "focus-stuck-cases: the retry"
}

# The night light's schedule goes on under focus: off takes over a change it slept through, and only such a change.
def focus-schedule-cases [w: path]: nothing -> nothing {
    let schedule = $w | path join home .local state color-grading schedule
    dir-create ($schedule | path dirname)
    let sunset = (date now) - 10min | format date "%H:%M"
    let sunrise = (date now) + 6hr | format date "%H:%M"
    $"($sunset)-($sunrise)" | save $schedule

    for case in [[began want]; ["1 hour ago" on] [now off]] {
        assert equal (toggle $w focus on).exit_code 0 "focus-schedule-cases: focus on"
        ^touch --date $case.began (state-file $w focus-previous)
        take $w toasts | ignore
        switched $w off focus off
        expect $w $"night light after a focus begun ($case.began)" (rec $w nightlight).state $case.want
        expect $w "the schedule is quiet" (take $w toasts) ["normal\tFocus mode\tTurned off"]
        assert equal (toggle $w nightlight off).exit_code 0 "focus-schedule-cases: night light off"
    }

    "sun" | save --force $schedule
    switched $w on focus on
    switched $w off focus off
}

def focus-busy-cases [w: path]: nothing -> nothing {
    # a part busy with its own flip exits 0 unchanged: on goes without it, off keeps focus and the record
    let holder = lock-hold $w nightlight
    assert equal (toggle $w focus on).exit_code 0 "focus-busy-cases: focus on"
    job kill $holder
    expect $w "busy part: on without it" [(rec $w nightlight).state (take $w toasts)] [off ["normal\tFocus mode\tTurned on, without nightlight"]]
    assert equal (toggle $w focus off).exit_code 0 "focus-busy-cases: focus off"
    assert equal (toggle $w focus on).exit_code 0 "focus-busy-cases: focus on"
    let holder = lock-hold $w nightlight
    let r = toggle $w focus off
    job kill $holder
    expect $w "busy part: off refused" [$r.exit_code (rec $w focus).state (state-file $w focus-previous | path exists)] [1 on true]
    assert equal (toggle $w focus off).exit_code 0 "focus-busy-cases: focus off"
    expect $w "busy part: retry clears focus" [(rec $w focus).state (rec $w nightlight).state] [off off]
    assert equal (take $w toasts) [
        "normal\tFocus mode\tTurned off" "normal\tFocus mode\tTurned on"
        "critical\tFocus mode\tSwitch to off failed: focus mode: still on: nightlight" "normal\tFocus mode\tTurned off"
    ] "focus-busy-cases: the refusal, then the retry"
}

def powermode-cases [w: path]: nothing -> nothing {
    expect $w "powermode starts auto" ((toggle $w powermode get).stdout | str trim) auto
    let r = toggle $w powermode set balanced
    expect $w "balanced exit" $r.exit_code 0
    expect $w "balanced from tlp" (rec $w powermode | select state on) {state: balanced, on: true}
    expect $w "balanced toast" (take $w toasts) ["normal\tPower mode\tBalanced"]
    # the bar's selector names auto as a value of its own, never empty
    assert equal (toggle $w powermode set performance).exit_code 0 "powermode-cases: powermode set performance"
    expect $w "performance" ((toggle $w powermode get).stdout | str trim) performance
    "1 1\n" | save --force ($w | path join run tlp last_pwr)
    expect $w "tlp restart is auto" (rec $w powermode).state auto
    assert equal (toggle $w powermode set power-saver).exit_code 0 "powermode-cases: powermode set power-saver"
    expect $w "power-saver" (rec $w powermode).state power-saver
    expect $w "saver flag" (open --raw (runtime $w | path join toggles powersaver) | str trim) on
    expect $w "saver reloads the bar" ((peek $w shell-calls) | str contains "shell reloadPowerMode") true
    assert equal (take $w toasts) [
        "normal\tPower mode\tPerformance" "normal\tPower mode\tPower saver"
    ] "powermode-cases: performance, then the saver"

    let r = failing $w tlp '^performance' 1 "Error: tlp is disabled" powermode set performance
    expect $w "tlp failure" $r [1 ["critical\tPower mode\tSwitch to Performance failed, now Power saver: Error: tlp is disabled"]]
    expect $w "tlp failure: mode stays" (rec $w powermode).state power-saver

    # in a Hyprland session the saver flip reloads it, and a failed reload is logged, not dropped
    inject $w hyprctl '^reload' 1 "no hyprland"
    let r = sb $w env HYPRLAND_INSTANCE_SIGNATURE=test ($TOGGLES | path join toggle-powermode.nu) set auto
    heal $w hyprctl
    let logged = "power saver off: hyprland reload failed: hyprctl reload: no hyprland"
    expect $w "auto: failed reload logged" [$r.exit_code ($r.stderr | str contains $logged)] [0 true]
    expect $w "auto drops the forced mode" [(runtime $w | path join toggles powermode | path exists) (rec $w powermode).state] [false auto]
    expect $w "auto: saver off" (open --raw (runtime $w | path join toggles powersaver) | str trim) off
    assert equal (toggle $w powermode set balanced).exit_code 0 "powermode-cases: powermode set balanced"
    reboot $w
    expect $w "reboot is auto" (rec $w powermode).state auto
    expect $w "toggle cycles from auto" ([1 2 3 4] | each {
        assert equal (toggle $w powermode toggle).exit_code 0 "powermode-cases: powermode toggle"
        (rec $w powermode).state
    }) [balanced performance power-saver auto]
    expect $w "unknown mode exits 2" (toggle $w powermode set turbo).exit_code 2
    assert equal (take $w toasts) [
        "normal\tPower mode\tAuto" "normal\tPower mode\tBalanced" "normal\tPower mode\tBalanced"
        "normal\tPower mode\tPerformance" "normal\tPower mode\tPower saver" "normal\tPower mode\tAuto"
    ] "powermode-cases: a whole cycle"
}

# A notebook held at an 80% charge stop: a full charge lifts it until off or a reboot, which tlp undoes at boot.
def charge-cases [w: path]: nothing -> nothing {
    let stop = $w | path join power BAT0 charge_control_end_threshold
    expect $w "charge starts held" (rec $w charge | select state available) {state: off, available: true}
    switched $w on charge on
    expect $w "charge lifts the stop" (open --raw $stop | str trim) "100"
    expect $w "charge on toast" (take $w toasts) ["normal\tFull charge once\tTurned on"]
    switched $w off charge toggle
    expect $w "charge restores the stop" (open --raw $stop | str trim) "80"
    assert equal (take $w toasts) ["normal\tFull charge once\tTurned off"] "charge-cases: the stop restored"

    assert equal (toggle $w charge on).exit_code 0 "charge-cases: charge on"
    reboot $w
    "80\n" | save --force $stop
    expect $w "reboot holds it again" (rec $w charge).state off
    assert equal (take $w toasts) ["normal\tFull charge once\tTurned on"] "charge-cases: the reboot itself is quiet"

    let r = failing $w tlp '^fullcharge' 1 "Error: no battery" charge on
    expect $w "charge failure" $r [1 ["critical\tFull charge once\tSwitch to on failed: Error: no battery"]]
    expect $w "charge failure: stays held" (rec $w charge).state off

    "100\n" | save --force $stop
    expect $w "a full stop has nothing to lift" (rec $w charge).available false
}

def glass-cases [w: path]: nothing -> nothing {
    let overlays = {||
        [ghostty-glass.conf kitty-glass.conf] | each {|f|
            state-file $w $f | if ($in | path exists) { open --raw $in | str trim } else { "" }
        }
    }
    expect $w "glass starts glass" (rec $w glass | select state on) {state: glass, on: false}

    switched $w solid glass set solid
    expect $w "solid overlays" (do $overlays) ["background-opacity = 1.0" "background_opacity 1.0"]
    expect $w "solid toast" (take $w toasts) ["normal\tGlass\tSolid"]
    expect $w "solid pings the bar" ("toggle-glass.nu" in (take $w events)) true
    # a browser's chrome cannot follow live: its theme verb, rerun by the toggle, reads solid as opaque
    let browser_boost = {|| with-env {XDG_STATE_HOME: ($w | path join home .local state)} { opacity-boost {} --toggled } }
    expect $w "solid makes the browsers' chrome opaque" (do $browser_boost) 1.0
    reboot $w
    expect $w "solid survives a reboot" (rec $w glass).state solid

    switched $w glass glass toggle
    expect $w "glass drops the overlays" (do $overlays) ["" ""]
    expect $w "glass gives the browsers back their glass" (do $browser_boost) 0.0
    assert equal (take $w toasts) ["normal\tGlass\tGlass"] "glass-cases: back to glass"

    # power saver's one blur pass lifts the glass a theme verb wrote; a terminal without one keeps its own
    dir-create ($w | path join home .config dotfiles)
    "background-opacity = 0.8\n" | save --force ($w | path join home .config dotfiles ghostty-style.conf)
    dir-create (runtime $w | path join toggles)
    "on" | save --force (runtime $w | path join toggles powersaver)
    expect $w "saver sync exit" (toggle $w glass sync).exit_code 0
    expect $w "saver lifts the glass" (do $overlays) ["background-opacity = 0.9" ""]
    expect $w "saver sync is quiet" (take $w toasts) []
    # a theme or glass_opacity change rewrites the style, whose --then sync lifts the new opacity, not the old one
    "background-opacity = 0.7\n" | save --force ($w | path join home .config dotfiles ghostty-style.conf)
    assert equal (toggle $w glass sync).exit_code 0 "glass-cases: glass sync"
    expect $w "a new style moves the lift" (do $overlays) ["background-opacity = 0.8" ""]
    # the saver flag is volatile, the lift is not: the shell's powermode sync after a reboot drops it, no flip needed
    reboot $w
    expect $w "powermode sync exit" (toggle $w powermode sync).exit_code 0
    expect $w "a reboot drops the saver lift" (do $overlays) ["" ""]
    expect $w "unknown glass mode exits 2" (toggle $w glass set frosted).exit_code 2

    # presses while a flip runs wait for it and step from the last one's wish: five from glass end solid, one apply
    assert (take $w toasts | is-empty) "glass-cases: a sync or a refused mode left a toast"
    burst $w glass 5 toggle
    expect $w "burst ends where its last press aimed" (rec $w glass).state solid
    expect $w "burst applies once" (take $w toasts) ["normal\tGlass\tSolid"]
    assert equal (toggle $w glass set glass).exit_code 0 "glass-cases: glass set glass"
    assert equal (take $w toasts) ["normal\tGlass\tGlass"] "glass-cases: after the burst"
}

# color grading cycles off, warm contrast, grayscale: a burst of four from off ends on warm contrast, set once
def grading-cases [w: path]: nothing -> nothing {
    take $w calls | ignore
    burst $w color-grading 4 toggle
    expect $w "grading burst ends where its last press aimed" (peek $w preset) warm-contrast
    let sets = take $w calls | where $it starts-with "color-grading.py set preset"
    expect $w "grading burst sets once" $sets ["color-grading.py set preset warm-contrast"]
    expect $w "grading burst toasts once" (take $w toasts) ["normal\tColor grading\tWarm contrast"]
    switched $w off color-grading off
    assert equal (take $w toasts) ["normal\tColor grading\tOff"] "grading-cases: off after the burst"
}

# The schedule's plan is a pure function of the clock and the location, both injected; a run applies it and arms the
# next change.
def nightlight-cases [w: path]: nothing -> nothing {
    let schedule = $w | path join home .local state color-grading schedule
    let plan = {|text, now, coords|
        dir-create ($schedule | path dirname)
        $text | save --force $schedule
        let run = toggle $w nightlight schedule --plan --now $now --coords $coords
        assert equal $run.exit_code 0 $"nightlight-cases: no plan for ($text) at ($now): ($run.stderr)"
        $run.stdout | from json
    }
    let at = {|moment| $moment | into datetime | into int }

    let fixed = do $plan "20:00-07:00" "2026-12-22T21:00:00+01:00" ""
    expect $w "fixed: on in the evening" [$fixed.on (do $at $fixed.next)] [true (do $at 2026-12-23T07:00:00+01:00)]
    let fixed = do $plan "20:00-07:00" "2026-12-22T06:00:00+01:00" ""
    expect $w "fixed: on before the end" [$fixed.on (do $at $fixed.next)] [true (do $at 2026-12-22T07:00:00+01:00)]
    let fixed = do $plan "20:00-07:00" "2026-06-21T12:00:00+02:00" ""
    expect $w "fixed: off at noon" [$fixed.on (do $at $fixed.next)] [false (do $at 2026-06-21T20:00:00+02:00)]

    # Berlin: sunrise 08:16 and sunset 15:54 local on the winter solstice, within the equation's minute
    let sun = do $plan sun "2026-12-22T12:00:00+01:00" "52.52,13.40"
    let sunset = (do $at 2026-12-22T15:54:00+01:00)
    expect $w "sun: off by day" [$sun.on (((do $at $sun.next) - $sunset | math abs) < 120_000_000_000)] [false true]
    let sun = do $plan sun "2026-12-22T21:00:00+01:00" "52.52,13.40"
    let sunrise = (do $at 2026-12-23T08:16:00+01:00)
    expect $w "sun: on by night" [$sun.on (((do $at $sun.next) - $sunrise | math abs) < 120_000_000_000)] [true true]
    # Longyearbyen: polar night on, polar day off, each held to the next local midnight
    expect $w "sun: polar night" (do $plan sun "2026-12-22T12:00:00+01:00" "78.22,15.65").on true
    expect $w "sun: polar day" (do $plan sun "2026-06-21T12:00:00+02:00" "78.22,15.65").on false
    expect $w "sun without a location fails" (do { "sun" | save --force $schedule; (toggle $w nightlight schedule --plan --coords "").exit_code }) 1

    "20:00-07:00" | save --force $schedule
    take $w calls | ignore
    expect $w "schedule run exit" (toggle $w nightlight schedule --now "2026-12-22T21:00:00+01:00").exit_code 0
    expect $w "schedule turns it on" (rec $w nightlight).state on
    let calls = take $w calls
    let timer = "systemd-run --user --quiet --unit=color-grading-schedule --on-calendar="
    expect $w "schedule arms the next change" ($calls | any { $in starts-with $timer }) true
    expect $w "schedule toast" (take $w toasts) ["normal\tNight light\tTurned on"]
    # a login whose state already matches the plan switches nothing: no "Already on" toast
    expect $w "schedule rerun exit" (toggle $w nightlight schedule --now "2026-12-22T22:00:00+01:00").exit_code 0
    expect $w "schedule rerun is quiet" (take $w toasts) []
    take $w calls | ignore

    "off" | save --force $schedule
    expect $w "schedule off exit" (toggle $w nightlight schedule).exit_code 0
    expect $w "schedule off drops the timer" ((take $w calls) | any { $in == "systemctl --user stop color-grading-schedule.timer" }) true
    expect $w "schedule off leaves the state" (rec $w nightlight).state on
}

# what the root helper does to the profile, and a rejoin that fails; a login without secrets, nothing trusted yet
def trust-rejoin-cases [w: path]: nothing -> nothing {
    assert (($w | path join nm | path type) == dir) "trust-rejoin-cases: no /etc/NetworkManager in the world, the helper would write the real one"
    assert ((peek $w con-type) == "802-3-ethernet") "trust-rejoin-cases: starts from the wired profile the world begins with"
    # a wifi profile takes the hardware mac while trusted and a random one again once forgotten
    put $w con-type 802-11-wireless
    take $w calls | ignore
    expect $w "wifi trust exit" (toggle $w trust-network on).exit_code 0
    let modifies = take $w calls | where $it starts-with "nmcli connection modify"
    expect $w "wifi trust: hardware mac, ipv6 back" ($modifies | each { str trim --right }) [
        "nmcli connection modify 00000000-0000-0000-0000-000000000001 802-11-wireless.cloned-mac-address permanent"
        "nmcli connection modify 00000000-0000-0000-0000-000000000001 ipv6.method auto"
    ]
    expect $w "wifi untrust exit" (toggle $w trust-network off).exit_code 0
    let modifies = take $w calls | where $it starts-with "nmcli connection modify"
    expect $w "wifi untrust: a random mac again" ($modifies | each { str trim --right }) [
        "nmcli connection modify 00000000-0000-0000-0000-000000000001 802-11-wireless.cloned-mac-address"
    ]
    put $w con-type 802-3-ethernet
    take $w toasts | ignore

    # a failed rejoin stores nothing: the option keeps its list
    inject $w nmcli "^connection up" 1 "Error: Connection activation failed"
    let r = toggle $w trust-network on
    expect $w "failed rejoin: exit" $r.exit_code 1
    expect $w "failed rejoin: nothing stored" (open (world $w option.nuon)) []
    rm --force (world $w fail nmcli)
    take $w toasts | ignore
    # the failed rejoin left the mac on the dispatcher's list: forgotten again
    expect $w "failed rejoin: cleanup" (toggle $w trust-network on).exit_code 0
    expect $w "failed rejoin: cleanup off" (toggle $w trust-network off).exit_code 0
    take $w toasts | ignore
}

# a phone's hotspot (a password, a random gateway mac) is trusted by its ssid, an open network of that name by its mac
def trust-hotspot-cases [w: path, keys: path]: nothing -> nothing {
    assert ($keys | path join pgp private.asc | path exists) "trust-hotspot-cases: the secrets are locked, no ssid can be stored"
    assert ($MAC =~ '^.[26ae]:') "trust-hotspot-cases: the gateway's mac is no random one"
    let secret = $keys | path join trusted-wifi
    let live = $w | path join nm trusted-wifi
    put $w con-type 802-11-wireless
    put $w con-keyed "my phone\nwpa-psk\n"

    expect $w "hotspot trust exit" (toggle $w trust-network on).exit_code 0
    expect $w "hotspot trust stores the ssid" [(open --raw $secret) (open --raw $live)] ["my phone\n" "my phone\n"]
    expect $w "hotspot trust lists no mac" (open --raw ($w | path join nm trusted-gateways)) ""
    expect $w "hotspot keeps its random mac" (take $w calls | any { $in =~ 'cloned-mac-address permanent' }) false
    expect $w "hotspot trusted: on" (rec $w trust-network).state on
    expect $w "hotspot untrust exit" (toggle $w trust-network off).exit_code 0
    expect $w "hotspot untrust empties both lists" [(open --raw $secret) (open --raw $live)] ["" ""]
    expect $w "hotspot untrusted: off" (rec $w trust-network).state off
    assert equal (take $w toasts) [
        "normal\tTrusted network\tTrusted my phone by its password" "normal\tTrusted network\tForgot my phone"
    ] "trust-hotspot-cases: toasts"

    put $w con-keyed "my phone\n\n"
    expect $w "open network trust exit" (toggle $w trust-network on).exit_code 0
    expect $w "open network: no ssid listed" [(open --raw $secret) (open --raw $live)] ["" ""]
    expect $w "open network untrust exit" (toggle $w trust-network off).exit_code 0
    put $w con-keyed ""
    put $w con-type 802-3-ethernet
    take $w toasts | ignore
    take $w calls | ignore
}

# homelab and proton hand over to each other; a proton that fails gives the homelab back
def tunnel-cases [w: path]: nothing -> nothing {
    let up = {|link| $w | path join net $link | path exists }
    assert not (do $up wg0) "tunnel-cases: starts with the homelab up"
    assert not (do $up proton0) "tunnel-cases: starts with proton up"
    assert equal (toggle $w vpn on).exit_code 0 "tunnel-cases: vpn on"
    switched $w proton route set proton
    expect $w "proton takes the homelab down" [(do $up wg0) (do $up proton0)] [false true]
    switched $w on vpn on
    expect $w "homelab takes proton down" [(do $up wg0) (do $up proton0)] [true false]
    take $w toasts | ignore

    # the cli loses its last request with the tunnel it took down and exits 1 without a word: the switch went through
    switched $w proton route set proton
    take $w toasts | ignore
    touch (world $w proton-offline)
    let r = toggle $w vpn on
    rm (world $w proton-offline)
    expect $w "proton down but exit 1" [$r.exit_code (do $up wg0) (do $up proton0)] [0 true false]
    expect $w "proton down but exit 1: toast" (take $w toasts) ["normal\tHomelab VPN\tTurned on"]

    # a proton that stays up is a failure
    switched $w proton route set proton
    take $w toasts | ignore
    let r = failing $w protonvpn '^disconnect' 1 "no reply" vpn on
    expect $w "proton stays up" $r [1 ["critical\tHomelab VPN\tSwitch to on failed: no reply"]]
    expect $w "proton stays up: alone" [(do $up wg0) (do $up proton0)] [false true]
    assert equal (toggle $w vpn off).exit_code 0 "tunnel-cases: vpn off beside proton"
    switched $w on vpn on

    let r = failing $w protonvpn '^connect' 1 "Connection failed: no server" route set proton
    expect $w "failed proton: homelab back" [$r.0 (do $up wg0) (do $up proton0)] [1 true false]
    assert equal (toggle $w vpn off).exit_code 0 "tunnel-cases: vpn off"
    touch (world $w units system portmaster.service)
    take $w toasts | ignore

    # a background retry: the failure exits as ever, without a toast
    inject $w protonvpn "^connect" 1 "Connection failed: no server"
    # through env: the sandbox clears the caller's
    let r = sb $w env TOGGLES_SILENT=1 ($TOGGLES | path join toggle-route.nu) set proton
    heal $w protonvpn
    expect $w "silent failure" [$r.exit_code (take $w toasts)] [1 []]
    touch (world $w units system portmaster.service)
}

# One tunnel however the presses meet: from offline, and with one toggle pressed while the other still raises its own.
def tunnel-race-cases [w: path]: nothing -> nothing {
    let up = {|| [wg0 proton0] | where {|link| $w | path join net $link | path exists } }
    assert equal (do $up) [] "tunnel-race-cases: starts with a tunnel up"

    # offline remembers the homelab, but the way back leads to proton
    assert equal (toggle $w vpn on).exit_code 0 "tunnel-race-cases: vpn on"
    switched $w offline route set offline
    switched $w proton route set proton
    expect $w "offline to proton" (do $up) [proton0]
    switched $w on vpn on
    switched $w offline route set offline
    let r = failing $w protonvpn '^connect' 1 "Connection failed: no server" route set proton
    expect $w "offline to a failed proton: homelab back" [$r.0 (do $up)] [1 [wg0]]
    assert equal (toggle $w vpn off).exit_code 0 "tunnel-race-cases: vpn off"
    take $w toasts | ignore

    # the first press is held inside its own raise until the second one is through
    let races = [
        [first hold reached second links loser];
        [[route set proton] proton-hold proton-dialing [vpn on] [wg0]
            "critical\tRoute\tSwitch to ProtonVPN failed, now Direct: Homelab VPN was switched on meanwhile"]
        [[vpn on] wg-hold wg-raising [route set proton] [proton0]
            "critical\tHomelab VPN\tSwitch to on failed: ProtonVPN was switched on meanwhile"]
    ]
    for race in $races {
        let what = $"($race.first | str join ' '), then ($race.second | str join ' ')"
        let done = $w | path join $"race-($race.hold)"
        touch (world $w $race.hold)
        job spawn { (toggle $w $race.first.0 ...($race.first | skip 1)).exit_code | into string | save --force $done }
        await $"($what): the first press" { world $w $race.reached | path exists }
        let second = toggle $w $race.second.0 ...($race.second | skip 1)
        rm (world $w $race.hold)
        await $"($what): the first press done" { ($done | path exists) and (open --raw $done) != "" }
        expect $w $"($what): the last press wins" [(do $up) $second.exit_code (open --raw $done)] [$race.links 0 "1"]
        expect $w $"($what): the first says why" ($race.loser in (take $w toasts)) true
        for link in (do $up) { ^rmdir ($w | path join net $link) }
    }

    # a homelab that never comes up is no reason to drop the proton still dialing
    touch (world $w proton-hold)
    rm --force (world $w proton-dialing)
    let done = $w | path join race-failed
    job spawn { (toggle $w route set proton).exit_code | into string | save --force $done }
    await "proton dialing" { world $w proton-dialing | path exists }
    let r = failing $w wg-quick '^up' 1 "no route to the lab" vpn on
    rm (world $w proton-hold)
    await "proton done" { ($done | path exists) and (open --raw $done) != "" }
    expect $w "a failed homelab leaves the dial alone" [$r.0 (do $up) (open --raw $done)] [1 [proton0] "0"]
}

# The dispatcher's note of my tor route, stopped for a portal window: a route I pick meanwhile replaces it.
def portal-tor-note-cases [w: path]: nothing -> nothing {
    let note = $w | path join run persona-portal-tor
    for route in [direct proton tor] {
        touch $note
        assert (not (unit-up $w tor-router.service)) "portal-tor-note-cases: tor runs, nothing was stopped for a portal"
        assert equal (toggle $w route set $route).exit_code 0 $"portal-tor-note-cases: route set ($route)"
        expect $w $"route ($route) in a portal window drops the note" ($note | path exists) false
        assert equal (toggle $w route set direct).exit_code 0 "portal-tor-note-cases: route set direct"
    }

    # auto-vpn's own connect is no pick of mine
    touch $note
    assert equal (toggle $w route set proton --keep-tor).exit_code 0 "portal-tor-note-cases: a background proton"
    expect $w "a background proton keeps the note" ($note | path exists) true
    rm $note

    # a refused window says why, in the dispatcher's words
    let dispatcher = $w | path join dispatcher 90-anonymous-persona
    "#!/bin/sh\necho 'the Tor route is on, switch to Direct first' >&2\nexit 1\n" | save $dispatcher
    ^chmod +x $dispatcher
    take $w toasts | ignore
    let r = toggle $w portal on
    expect $w "refused portal" [$r.exit_code (take $w toasts)] [
        1 ["critical\tCaptive portal\tSwitch to on failed: toggle-root: the Tor route is on, switch to Direct first"]
    ]
}

def trust-cases [w: path]: nothing -> nothing {
    expect $w "away: offered, off" (rec $w trust-network | select state available) {state: off, available: true}
    # an owner's locked secrets: the mac never goes to the option, the public repo's platform file
    let r = toggle $w trust-network on
    expect $w "owner locked: on refused" [$r.exit_code (open (world $w option.nuon))] [1 []]
    let toast = "critical\tTrusted network\tSwitch to on failed: configs/secrets is locked: unlock it to trust this network"
    expect $w "owner locked toast" (take $w toasts | last) $toast

    # a login without secrets keeps the list in the option
    let profile = $w | path join home .config dotfiles profile.nuon
    "{capabilities: []}" | save --force $profile
    let r = toggle $w trust-network on
    expect $w "trust exit" $r.exit_code 0
    expect $w "trust stores the gateway" (open (world $w option.nuon)) [$MAC]
    # the root helper's half is live: the list and the rejoin, no apply
    expect $w "trust lists it for the dispatcher" (open --raw ($w | path join nm trusted-gateways)) $"($MAC)\n"
    let calls = take $w calls
    expect $w "trust rejoins the link" ($calls | any { $in starts-with "nmcli connection up 00000000-0000-0000-0000-000000000001" }) true
    expect $w "trust runs no dot apply" ($calls | any { $in starts-with "dot apply" }) false
    let said = ["normal\tTrusted network\tTrusted enp16s0, gateway aa:bb:cc:00:11:22"]
    expect $w "trust toast" (take $w toasts) $said
    # the rejoin's dispatchers marked the link
    expect $w "trusted: on" (rec $w trust-network).state on
    let r = toggle $w trust-network off
    expect $w "untrust exit" $r.exit_code 0
    expect $w "untrust drops the gateway" (open (world $w option.nuon)) []
    expect $w "untrust empties the dispatcher's list" (open --raw ($w | path join nm trusted-gateways)) ""
    expect $w "untrusted: off" (rec $w trust-network).state off
    assert equal (take $w toasts) [
        "normal\tTrusted network\tForgot enp16s0, gateway aa:bb:cc:00:11:22"
    ] "trust-cases: the gateway dropped"

    trust-rejoin-cases $w

    # a gateway trusted by home_gateways is home: not offered, and on refuses
    "enp16s0\n" | save --force ($w | path join run home-network)
    "enp16s0\n" | save --force ($w | path join run trusted-network)
    expect $w "home: says so" (rec $w trust-network | select state text available) {state: off, text: home, available: false}
    let r = toggle $w trust-network off
    expect $w "home: off refused" [$r.exit_code (open (world $w option.nuon))] [0 []]
    rm ($w | path join run home-network) ($w | path join run trusted-network)
    assert equal (take $w toasts) ["normal\tTrusted network\tAlready off"] "trust-cases: nothing to untrust at home"

    # off a gateway nobody listed: refused with the reason, nothing written
    "enp16s0\n" | save --force ($w | path join run trusted-network)
    let r = toggle $w trust-network off
    expect $w "unlisted off exit" $r.exit_code 1
    let toast = "critical\tTrusted network\tSwitch to off failed: configs/secrets is locked: unlock it to change the trusted list"
    expect $w "unlisted off toast" (take $w toasts | last) $toast
    rm ($w | path join run trusted-network)

    # unlocked: the secret takes the list, the option stays empty, and no apply is needed
    let keys = $w | path join secrets keys
    dir-create ($keys | path join pgp)
    "plaintext key\n" | save --force ($keys | path join pgp private.asc)
    take $w calls | ignore
    let r = toggle $w trust-network on
    expect $w "unlocked trust exit" $r.exit_code 0
    expect $w "unlocked trust stores the secret" [(open --raw ($keys | path join trusted-gateways)) (open (world $w option.nuon))] [$"($MAC)\n" []]
    expect $w "unlocked trust runs no dot" (take $w calls | where $it starts-with "dot ") []
    expect $w "unlocked trust toast" (take $w toasts) $said
    let r = toggle $w trust-network off
    expect $w "unlocked untrust exit" $r.exit_code 0
    expect $w "unlocked untrust empties the secret" (open --raw ($keys | path join trusted-gateways)) ""
    assert equal (take $w toasts) [
        "normal\tTrusted network\tForgot enp16s0, gateway aa:bb:cc:00:11:22"
    ] "trust-cases: the secret emptied"
    trust-hotspot-cases $w $keys
    rm --recursive $keys

    # no default route (offline): nothing to trust
    put $w networking disabled
    expect $w "no uplink: says so" (rec $w trust-network | select state text available) {state: off, text: "no network", available: false}
    put $w networking enabled
    "{capabilities: [secrets]}" | save --force $profile
}

# a socket-activated service: off takes its socket too, or the next client starts it again
def service-cases [w: path]: nothing -> nothing {
    $"(peek $w known-units)\ndocker.service\ndocker.socket\n" | save --force (world $w known-units)
    touch (world $w units system docker.socket)
    expect $w "docker: a listening socket is on" (rec $w docker | select state available) {state: on, available: true}
    assert equal (toggle $w docker off).exit_code 0 "service-cases: docker off"
    expect $w "docker off takes the socket" [(unit-up $w docker.service) (unit-up $w docker.socket)] [false false]
    assert equal (toggle $w docker on).exit_code 0 "service-cases: docker on"
    expect $w "docker on brings both" [(unit-up $w docker.service) (unit-up $w docker.socket)] [true true]
    assert equal (take $w toasts) ["normal\tDocker\tTurned off" "normal\tDocker\tTurned on"] "service-cases: off, then on"
}

# What a game stopped comes back at its end by gamemode's mark: an off drops it, whether the server still ran or not.
def game-mark-cases [w: path]: nothing -> nothing {
    let mark = runtime $w | path join toggles gamemode-vllm
    dir-create ($mark | path dirname)
    $"(peek $w known-units)\nvllm.socket\n" | save --force (world $w known-units)

    "vllm.socket" | save $mark
    switched $w off vllm off
    expect $w "an off during a game lasts" ($mark | path exists) false

    "vllm.socket" | save $mark
    switched $w on vllm on
    expect $w "an on during a game keeps the mark" ($mark | path exists) true
    switched $w off vllm off
    expect $w "on, then off during a game lasts" ($mark | path exists) false
}

# A press while a switch still runs goes back to where the first one came from, my own wallpaper and its palette.
def theme-mode-cases [w: path]: nothing -> nothing {
    let wal = $w | path join home .cache wal
    let mine = $w | path join home mine.png
    dir-create $wal
    "" | save $mine
    ^cp ($REPO | path join themes atuel.json) (world $w mine.json)
    ^cp (world $w mine.json) ($wal | path join colors.json)
    ^ln -s $mine ($wal | path join wallpaper)
    "pywal" | save ($wal | path join nvim_theme)
    let now = {|| [(^readlink ($wal | path join wallpaper) | path basename) (open --raw ($wal | path join nvim_theme))] }
    let light = "atuel-light"
    let light_wallpaper = (open ($REPO | path join themes $"($light).json")).wallpaper

    let first = job spawn { toggle $w theme-mode | job send 0 --tag (job id) }
    await "the first switch's wallpaper" { (^readlink ($wal | path join wallpaper) | path basename) == $light_wallpaper }
    expect $w "the first switch is under way" (rec $w theme-mode).state dark
    let second = job spawn { toggle $w theme-mode | job send 0 --tag (job id) }
    await "the second switch's wallpaper" { (^readlink ($wal | path join wallpaper)) == $mine }
    "" | save (world $w theme-go)
    expect $w "both presses exit" ([$first $second] | each { (job recv --tag $in --timeout $LOCK_TAKEN_WAIT_MAX).exit_code }) [0 0]
    expect $w "back on my wallpaper" (do $now) [mine.png pywal]
    expect $w "a replaced switch raises no alarm" (take $w toasts | where $it =~ critical) []

    switched $w light theme-mode
    expect $w "the pair's theme" (do $now) [$light_wallpaper $light]
    switched $w dark theme-mode
    expect $w "and back" (do $now) [mine.png pywal]
}

# reapply replays the saved expressions in the order they were saved: a mirror after a scale stays a mirror
def monitor-cases [w: path]: nothing -> nothing {
    let dir = runtime $w | path join toggles
    dir-create $dir

    let scale = 'hl.monitor({ output = "HDMI-A-1", scale = 1.5 })'
    let mirror = 'hl.monitor({ output = "HDMI-A-1", mirror = "DP-1" })'

    $" ($scale)" | save --force ($dir | path join monitor-HDMI-A-1-scale)
    $" ($mirror)" | save --force ($dir | path join monitor-HDMI-A-1-layout)
    ^touch -d "2026-01-01 00:00:00" ($dir | path join monitor-HDMI-A-1-scale)
    ^touch -d "2026-01-01 00:00:01" ($dir | path join monitor-HDMI-A-1-layout)

    let ages = [scale layout] | each {|part| ls ($dir | path join $"monitor-HDMI-A-1-($part)") | get 0.modified }
    assert ($ages.0 < $ages.1) $"monitor-cases: the scale is not the older record: ($ages | to nuon)"
    let before = peek $w calls | lines | length
    let r = toggle $w monitor-scale reapply
    let evals = peek $w calls | lines | skip $before | where { $in | str starts-with "hyprctl eval " }
        | str replace "hyprctl eval " ""

    expect $w "monitor reapply exit" $r.exit_code 0
    expect $w "reapply keeps the saved order" $evals [$scale $mirror]
    rm ($dir | path join monitor-HDMI-A-1-scale) ($dir | path join monitor-HDMI-A-1-layout)
}

# hyprctl over a monitors.json that each hl.monitor changes; an output named in monitors-stuck stays as it is
const HYPRCTL_STUB = '
case "$*" in
  "-j monitors all") cat $W/monitors.json ;;
  "eval "*)
    name=$(echo "$2" | sed -n "s/.*output = \"\(desc:\)\{0,1\}\([^\"]*\)\".*/\2/p")
    mirror=$(echo "$2" | sed -n "s/.*mirror = \"\([^\"]*\)\".*/\1/p")
    case "$2" in *"disabled = true"*) off=true ;; *) off=false ;; esac
    if ! grep -qsx "$name" $W/monitors-stuck; then
      jq --arg n "$name" --arg m "${mirror:-none}" --argjson off $off \
        "map(if .name == \$n or .description == \$n then .disabled = \$off | .mirrorOf = \$m else . end)" $W/monitors.json > $W/monitors.new
      mv $W/monitors.new $W/monitors.json
    fi
    echo ok ;;
esac'

# A notebook with a projector: each arrangement from each other one, and never a moment without a picture.
def arrange-cases [w: path]: nothing -> nothing {
    stub-write ($w | path join bin hyprctl) $HYPRCTL_STUB
    let screen = {|name|
        {
            name: $name, description: $"Test ($name)", width: 1920, height: 1080, refreshRate: 60.0, x: 0, y: 0
            scale: 1.0, transform: 0, disabled: false, mirrorOf: none
        }
    }
    let plugged = [(do $screen eDP-1) (do $screen HDMI-A-1)]
    let now = {|| open (world $w monitors.json) | each {|m| if $m.disabled { "off" } else { $m.mirrorOf } } }
    let shows = {extend: [none none], mirror: [none eDP-1], external: [off none], internal: [none off]}
    $plugged | to json | save --force (world $w monitors.json)

    for from in ($shows | columns) {
        for to in ($shows | columns) {
            expect $w $"arrange ($from)" [(toggle $w monitor-scale arrange $from).exit_code (do $now)] [0 ($shows | get $from)]
            expect $w $"arrange ($from) to ($to)" [(toggle $w monitor-scale arrange $to).exit_code (do $now)] [0 ($shows | get $to)]
        }
    }

    # a projector that stays dark keeps the panel on, and says so
    take $w toasts | ignore
    toggle $w monitor-scale arrange internal | ignore
    "Test HDMI-A-1\n" | save --force (world $w monitors-stuck)
    let r = toggle $w monitor-scale arrange external
    expect $w "a dark projector keeps the panel" [$r.exit_code (do $now)] [1 [none off]]
    let toast = take $w toasts | last
    assert ($toast =~ "^critical\tScreens\t.*HDMI-A-1 did not come on") $"arrange-cases: ($toast)"
    rm (world $w monitors-stuck)

    # the next projector on the port has none of this one's rules, live or saved
    take $w calls | ignore
    toggle $w monitor-scale arrange mirror | ignore
    expect $w "a projector's rule names the projector" (take $w calls | where $it =~ 'mirror = "eDP-1"' | str replace --regex ', mode.*' "") [
        'hyprctl eval hl.monitor({ output = "desc:Test HDMI-A-1"'
    ]
    toggle $w monitor-scale arrange extend | ignore
    for relation in [below above] { toggle $w monitor-scale position HDMI-A-1 $relation eDP-1 | ignore }
    expect $w "saved by what moves, the panel by its port" (open (world $w option.nuon) | get output | sort) ["desc:Test HDMI-A-1" eDP-1]

    # a closed lid is the machine's own, and keeps the panel off
    if (glob /proc/acpi/button/lid/*/state | any { open --raw $in | str contains closed }) { return }
    let unplugged = {|| sb $w ($REPO | path join configs desktop hyprland scripts lid.nu) unplugged }
    toggle $w monitor-scale arrange external | ignore
    expect $w "one of two screens unplugged" [(do $unplugged).exit_code (do $now)] [0 [off none]]
    open (world $w monitors.json) | where name == eDP-1 | append (do $screen FALLBACK) | to json | save --force (world $w monitors.json)
    expect $w "the projector unplugged" [(do $unplugged).exit_code (do $now | first)] [0 none]
}

def radio-cases [w: path]: nothing -> nothing {
    expect $w "wifi on" (rec $w wifi | select state available) {state: on, available: true}
    assert equal (toggle $w wifi off).exit_code 0 "radio-cases: wifi off"
    expect $w "wifi off" [(rec $w wifi).state (peek $w rfkill | lines | first)] [off "wlan blocked"]

    put $w wifi-hw missing
    let r = toggle $w wifi on
    expect $w "wifi without hardware" [$r.exit_code (take $w toasts | last)] [1 "critical\tWi-Fi\tSwitch to on failed: no wifi hardware"]

    put $w wifi-hw enabled
    assert equal (toggle $w wifi on).exit_code 0 "radio-cases: wifi on"

    expect $w "ethernet" (rec $w ethernet | select state available) {state: on, available: true}
    assert equal (toggle $w ethernet off).exit_code 0 "radio-cases: ethernet off"
    expect $w "ethernet off" (rec $w ethernet).state off
    assert equal (toggle $w ethernet on).exit_code 0 "radio-cases: ethernet on"
    expect $w "mobile hidden" (rec $w mobile).available false

    # a hung bluetoothd: the switch gives up after its timeout (its seconds cut short here) and says so
    let timeout = $w | path join bin timeout
    stub-write $timeout $TIMEOUT_STUB
    let r = failing $w bluetoothctl '^power off' hang "" bluetooth off
    expect $w "bluetooth hang" [$r.0 ($r.1 | last | str starts-with "critical\tBluetooth\tSwitch to off failed")] [1 true]
    rm $timeout
    rm --force --recursive ($w | path join bt hci0)
    expect $w "no adapter: hidden" (rec $w bluetooth | select state available) {state: off, available: false}
    dir-create ($w | path join bt hci0)

    # a broken probe is an error, never a quiet off or a radio gone missing
    inject $w nmcli '^-t -f ' 8 "Error: NetworkManager is not running."
    for t in [wifi ethernet mobile] {
        expect $w $"nmcli down: ($t) error" (rec $w $t | select state available) {state: error, available: true}
    }
    let r = toggle $w wifi toggle
    let toast = "critical\tWi-Fi\tSwitch failed: its state cannot be read: Error: NetworkManager is not running."
    expect $w "nmcli down: toggle refused" [$r.exit_code (take $w toasts | last)] [1 $toast]
    heal $w nmcli
    expect $w "nmcli back: wifi on" (rec $w wifi | select state available) {state: on, available: true}

    # vpn up fails in the helper: the cause reaches the toast
    let r = failing $w wg-quick '^up' 1 "RTNETLINK answers: Operation not permitted" vpn on
    expect $w "vpn failure" [$r.0 ($r.1 | last)] [1 "critical\tHomelab VPN\tSwitch to on failed: RTNETLINK answers: Operation not permitted"]
}

def firewall-cases [w: path]: nothing -> nothing {
    expect $w "firewall default" (rec $w firewall | select state text) {state: default, text: Default}
    assert equal (toggle $w firewall set restrictive).exit_code 0 "firewall-cases: firewall set restrictive"
    expect $w "restrictive" (rec $w firewall).state restrictive
    assert equal (toggle $w firewall set permissive).exit_code 0 "firewall-cases: firewall set permissive"
    expect $w "permissive" (rec $w firewall | select state text) {state: permissive, text: Permissive}
    expect $w "lowering toast" (take $w toasts | last) "critical\tFirewall\tLowered to Permissive"
    assert equal (toggle $w firewall set default).exit_code 0 "firewall-cases: firewall set default"
    expect $w "raise default" (rec $w firewall).state default
    assert equal (take $w toasts) ["normal\tFirewall\tDefault"] "firewall-cases: raised again"

    let units = peek $w known-units
    put $w known-units ($units | str replace "fw-lockdown.service" "")
    expect $w "firewall hidden without its units" (rec $w firewall).available false
    put $w known-units $units
}

def status-cases [w: path]: nothing -> nothing {
    let names = [route vpn anonymous-socks bluetooth wifi ethernet mobile firewall trust-network portal]
    let r = sb $w ($TOGGLES | path join status.nu) ...$names
    assert equal $r.exit_code 0 $"status-cases: status.nu: ($r.stderr)"
    let list = try { $r.stdout | from json } catch { [] }

    expect $w "status lists every network toggle" ($list | get name) ($names | sort)
    expect $w "status: no error" ($list | where state == error | get name) []
    # one that cannot load shares a process with others: they still answer
    let mixed = sb $w ($TOGGLES | path join status.nu) ...$names no-such-toggle | get stdout | from json
    expect $w "status: a broken toggle marks itself" ($mixed | where state == error | get name) [no-such-toggle]
    expect $w "status: beside a broken toggle" ($mixed | where name != no-such-toggle) $list
    expect $w "portal hidden without the dispatcher" ($list | where name == portal | get 0.available?) false

    let theme = rec $w theme-mode
    expect $w "theme without a palette is an error" ($theme | select state available) {state: error, available: true}
}

def groups []: nothing -> list<record> {
    let groups = [
        [name cases];
        [status {|w| status-cases $w }]
        [route {|w| route-cases $w }]
        [vpn-tor {|w| vpn-tor-cases $w }]
        [tunnels {|w| tunnel-cases $w }]
        [tunnel-race {|w| tunnel-race-cases $w }]
        [portal-tor-note {|w| portal-tor-note-cases $w }]
        [route-failure {|w| route-failure-cases $w }]
        [focus {|w| focus-cases $w }]
        [focus-stuck {|w| focus-stuck-cases $w }]
        [focus-schedule {|w| focus-schedule-cases $w }]
        [focus-busy {|w| focus-busy-cases $w }]
        [powermode {|w| powermode-cases $w }]
        [charge {|w| charge-cases $w }]
        [glass {|w| glass-cases $w }]
        [grading {|w| grading-cases $w }]
        [nightlight {|w| nightlight-cases $w }]
        [trust {|w| trust-cases $w }]
        [radio {|w| radio-cases $w }]
        [firewall {|w| firewall-cases $w }]
        [service {|w| service-cases $w }]
        [game-mark {|w| game-mark-cases $w }]
        [theme-mode {|w| theme-mode-cases $w }]
        [monitor {|w| monitor-cases $w }]
        [arrange {|w| arrange-cases $w }]
    ]
    assert (($groups.name | uniq) == $groups.name) $"groups: two groups in one world: ($groups.name | to nuon)"
    $groups
}

# Every group in a fresh world under root, side by side: a row per group, failed with each mismatch and the last stub
# calls when a check or a step went wrong.
export def toggles-run [root: path]: nothing -> list<record> {
    assert (($root | path type) == dir) $"toggles-run: no dir ($root)"
    groups | par-each {|g|
        let w = $root | path join $g.name
        dir-create $w

        let outcome = try { world-init $w; do $g.cases $w; null } catch {|err| $err.rendered? | default $err.msg }
        let failures = if ($w | path join failures | path exists) { open --raw ($w | path join failures) | lines } else { [] }
        let problems = $failures ++ (if $outcome == null { [] } else { [$outcome] })
        let got = if ($problems | is-empty) { [] } else { {problems: $problems, last_calls: (peek $w calls | lines | last 15)} }

        {case: $"toggles ($g.name)", ok: ($problems | is-empty), want: [], got: $got}
    }
}
