# Install from the Arch ISO or set up WSL from bootstrap/questions.nuon; unattended from BOOTSTRAP_*.

use std/assert
use log.nu *
use state.nu [SYSTEM_REPO LIB_DIR EMPTY_SKEL path-kind file-trim nu-bin text-render flag save-atomic]
use system.nu [system-pack system-unpack]
use platform.nu [platform-groups-all platform-files platform-options-read PLATFORM_NAME_FILE PLATFORM_LOCAL_FILES]
use profile.nu [PROFILE_CUSTOM profile-names profile-file profile-file-capabilities profile-owner-grant profile-copy]
use stage.nu [
    STAGE_KEY_FILE STAGE_ESP_MARKER STAGE_ESP_RUNNING STAGE_ESP_STOPPED STAGE_RESUME STAGE_SUDOERS_DROPIN STAGE_NEXT STAGE_REPORT
    STAGE_LUKS_DEVICE STAGE_UNIT STAGE_MKINITCPIO_DROPIN report-beacon-send stage-sudoers
]
use ../../platforms/homelab.nu [HOMELAB]
use homelab.nu [lsck0-reachable lsck0-drop LSCK0_SECTION]
use iso-install.nu [when-holds]
use proc.nu [wait-until retry succeeds]

const MIRRORLIST = "/etc/pacman.d/mirrorlist"
const PACMAN_CONF = "/etc/pacman.conf"
# the installed system's pacman.conf (base/pacman), whose ParallelDownloads the live one takes for pacstrap
const PACMAN_CONF_REPO = "configs/base/pacman/config/pacman.conf"
const PARALLEL_DOWNLOADS = '(?m)^#?\s*ParallelDownloads\s*=.*$'
const MIRROR_COUNTRIES = "/etc/pacman.d/mirror-countries"
const MIRROR_CANDIDATES = 5
const MIRROR_KEEP = 5
const MIRROR_RANKED_MIN = 3
const MIRROR_AGE_H = 12
const MIRROR_DOWNLOAD_TIMEOUT_S = 5
const REFLECTOR_WAIT = 90sec
const GEO_TIMEOUT_S = 3
# reflector's own timeouts bound each mirror, this its whole run
const REFLECTOR_TIMEOUT = 5min
const HOMELAB_MIRROR = $HOMELAB.mirror.arch
# the core database behind it, which answers only from the lab
const HOMELAB_MIRROR_PROBE = ($HOMELAB_MIRROR | str replace '$repo' core | str replace '$arch' x86_64) + "/core.db"

const KBD_MODEL_MAP = "/usr/share/systemd/kbd-model-map"
const ESP_SIZE_MIB = 1024
const LUKS_NAME = "root"
const PART_TYPE_ESP = "ef00"
const PART_TYPE_LUKS = "8309"
const PART_TYPE_ROOT = "8304"
const MOUNT = "/mnt"
# the system CA store, which lsck0-install names as an enterprise network's CA
const CA_BUNDLE = "/etc/ssl/certs/ca-certificates.crt"
const NM_CERTS = "/etc/NetworkManager/certs"
# a psk this long is the raw key in hex, which sae does not take
const WPA_PSK_HEX_LENGTH = 64
const BTRFS_OPTS = "noatime,compress=zstd"
const SUBVOLS = [
    [name mount]; ["@" "/"] ["@home" "/home"] ["@log" "/var/log"] ["@pkg" "/var/cache/pacman/pkg"]
    ["@libvirt" "/var/lib/libvirt/images"] ["@ollama" "/var/lib/ollama"] ["@docker" "/var/lib/docker"]
]
const LUKS_SECTOR_SIZE = 4096
const LUKS_FORMAT = [--type luks2 --cipher aes-xts-plain64 --key-size 512 --sector-size $LUKS_SECTOR_SIZE --pbkdf argon2id]
# argon2id memory: LUKS2's default, at most a quarter of MemAvailable, or luksFormat beside the live tmpfs is OOM-killed
const LUKS_PBKDF_MEMORY_MAX_KIB = 1048576
const LUKS_PBKDF_MEMORY_SHARE = 4
# the smallest tested machine's nominal size, less what firmware and kernel reserve before MemTotal counts it
const RAM_MIN_MIB = 2048
const RAM_RESERVED_PERCENT = 10
const MEMINFO = "/proc/meminfo"
const LUKS_OPEN = [--allow-discards --perf-no_read_workqueue --perf-no_write_workqueue --persistent]
# kernel-modules-hook from the start, else the install stage's kernel move deletes running modules (no nft) till reboot
const PACSTRAP = [
    base linux linux-firmware kernel-modules-hook mkinitcpio btrfs-progs cryptsetup binutils
    networkmanager sudo git git-lfs zsh zram-generator libfido2 nushell
]
const HOOKS = [base systemd autodetect microcode modconf kms keyboard sd-vconsole block sd-encrypt filesystems fsck]
# the initrd's systemd reads /etc/hostname, which mkinitcpio's systemd hook leaves out (it boots as archlinux)
const HOSTNAME_DROPIN = "/etc/mkinitcpio.conf.d/hostname.conf"
# base/boot/luks's sd-encrypt module list before the first build, else each build warns about qat_6xxx's firmware
const LUKS_CRYPTO_DROPIN = "/etc/mkinitcpio.conf.d/luks-crypto-modules.conf"
export const CMDLINE_TAIL = ("rw zswap.enabled=0 nmi_watchdog=0 slab_nomerge init_on_alloc=1 init_on_free=1 "
    + "randomize_kstack_offset=on vsyscall=none page_alloc.shuffle=1")
# openssh rides along, so ssh-sk-helper matches the libfido2 and openssl this -Sy brings
const SECRETS_TOOLS = [age age-plugin-yubikey git-crypt pcsclite ccid libfido2 yubikey-manager openssh]
const STAGE_KEY_BYTES = 64
# the least cryptsetup takes: a random key gains nothing from stretching
const STAGE_KEY_ITERATIONS = 1000
const ISO_LOG_TARGET = "/var/log/lsck0-install.log"
const SETUP_MODE_VAR = "/sys/firmware/efi/efivars/SetupMode-8be4df61-93ca-11d2-aa0d-00e098032b8c"
const REBOOT_DELAY = 10sec
const SYNC_WAIT = 120sec
const NETWORK_TIMEOUT_S = 10
const NETWORK_TRIES = 3
const NETWORK_BACKOFF = 3sec
const PING_TIMEOUT_S = 2
const PACSTRAP_TRIES = 5
const PACSTRAP_BACKOFF = 30sec
const MIRROR_PROBE_TIMEOUT_S = 2
const PLATFORM_NEW = "custom"
const SERVER = "server"
const SBCTL_MODULE = "base/boot/sbctl"
const ZRAM_MODULE = "base/zram"
const LOGIN_SHELL = "/usr/bin/zsh"
# the install's answer: base/networkmanager's own source, and the union 70-home-network reads until the first apply
const HOME_GATEWAYS = ["/etc/NetworkManager/home-gateways.local" "/etc/NetworkManager/home-gateways"]
const MAC_PATTERN = '^([0-9a-f]{2}:){5}[0-9a-f]{2}$'
const NETWORKD_LEASES = "/run/systemd/netif/leases"
const DIALOG_BOXES = [--checklist --inputbox --menu --msgbox --passwordbox]
export const TUI_WIDTH = 72
const TUI_WIDTH_MIN = 40
const TUI_MARGIN = 4
const TUI_BOX_ROWS = 4
const TUI_INPUT_ROWS = 7
const TUI_TEXT_MARGIN = 6
const TUI_HEIGHT_RESERVE = 4
const TUI_HEIGHT_MIN = 8
const TUI_BACKTITLE = "arch-dotfiles bootstrap"
const QUESTIONS = path self bootstrap/questions.nuon
const QUESTION_KINDS = [disk flag groups keymap menu password platform profile text]
const QUESTION_STEPS = [firmware home-network install-checks platform-load]
# what a `when` may name besides an answer
const QUESTION_FACTS = [host_wsl machine_wsl password_given setup_mode]
export const SECURE_BOOT_MODES = [microsoft off own]

def assume []: nothing -> bool { $env.BOOTSTRAP_ASSUME_YES? == "1" }

def tui []: nothing -> bool { $env.BOOTSTRAP_TUI? == "1" }

def env-or [name: string]: nothing -> string {
    assert ($name =~ '^[A-Z][A-Z0-9_]+$') $"env-or: '($name)' is no variable name"
    $env | get --optional $name | default ""
}

def one-line [value: string, label: string]: nothing -> string {
    assert ($label | is-not-empty) "one-line: a refusal without a label names no value"
    if $value =~ '[\n\r]' { die $"($label) must not contain a newline" }
    $value
}

def die [message: string] {
    assert ($message | str trim | is-not-empty) "die: no message, the install would stop without a reason"
    if (tui) { ^clear }
    error make {msg: $message}
}

def text-fill [text: string, values: record]: nothing -> string {
    assert ($text | is-not-empty) "text-fill: no text, a question or error would show blank"
    assert ($values | columns | all {|name| $name =~ '^\w+$' }) $"text-fill: tags ($values | columns | str join ' ') hold more than a name"
    $values | items {|name, value| {name: $name, value: $value} } | reduce --fold $text {|v, acc|
        let tag = $"{($v.name)}"
        if not ($acc | str contains $tag) { return $acc }
        let shown = if ($v.value | describe | str starts-with "list") { $v.value | str join " " } else { $v.value | default "" | into string }
        $acc | str replace --all $tag $shown
    }
}

def options-items [e: record, c: record]: nothing -> list<string> {
    let shown = $e.options | where {|o| when-holds $o.when? $c }
    let tags = $shown | get value
    assert equal ($tags | uniq) $tags $"options-items: ($tags | str join ' ') offers one answer twice"
    $shown | each {|o| [$o.value $o.label] } | flatten
}

def online []: nothing -> bool {
    let mirror = if ($MIRRORLIST | path exists) {
        open --raw $MIRRORLIST | lines | parse --regex '^\s*Server\s*=\s*(?<url>\S+)' | get --optional 0.url
    }

    let core = if $mirror == null { "https://archlinux.org" } else {
        $"($mirror | str replace '$repo' core | str replace '$arch' x86_64)/core.db"
    }

    let probes = [$core https://github.com]

    retry $NETWORK_TRIES $NETWORK_BACKOFF { $probes | all {|u| succeeds curl -fsI -m $NETWORK_TIMEOUT_S $u } }
}

def --env tui-init []: nothing -> nothing {
    if (assume) or ($env.TERM? | default dumb) == "dumb" or not (is-terminal --stdin) { return }

    # -Sy on the ephemeral live iso: only stock media lack dialog, the lsck0 iso ships it
    if (which dialog | is-empty) and not ((online) and (try { ^pacman -Sy --noconfirm --needed dialog; true } catch { false })) {
        log-warn "dialog unavailable, using plain prompts"
        return
    }

    $env.BOOTSTRAP_TUI = "1"
}

def --wrapped dlg [...args: string]: nothing -> string {
    assert equal ($args | get --optional 0) "--title" "dlg: a dialog starts with its title"
    assert ($args | any {|a| $a in $DIALOG_BOXES }) $"dlg: '($args | get --optional 1)' draws no box of ($DIALOG_BOXES | str join ' ')"
    # collected inside the try: a msgbox's empty stream piped out of it raises nu's "internal error"
    try { ^dialog --backtitle $TUI_BACKTITLE --cr-wrap --stdout ...$args | collect } catch { die (open $QUESTIONS).messages.aborted }
}

# Box width clamped to the terminal so a narrow console does not abort the install; TUI_WIDTH_MIN to TUI_WIDTH.
def tui-width []: nothing -> string {
    let cols = try { term size | get columns } catch { 0 }
    if $cols < 1 { return ($TUI_WIDTH | into string) }
    let width = [([($cols - $TUI_MARGIN) $TUI_WIDTH] | math min) $TUI_WIDTH_MIN] | math max
    assert ($width >= $TUI_WIDTH_MIN) $"tui-width: ($width) columns, dialog needs ($TUI_WIDTH_MIN)"
    assert ($width <= $TUI_WIDTH) $"tui-width: ($width) columns, height folds the text at ($TUI_WIDTH)"
    $width | into string
}

def height [text: string, rows: int]: nothing -> string {
    assert ($rows > 0) $"height: ($rows) rows leave no room for the box's own frame"
    let wanted = ($text | ^fold -s -w ($TUI_WIDTH - $TUI_TEXT_MARGIN) | lines | length) + $rows
    # clamped to the terminal, so long content scrolls inside the box instead of aborting the install
    let avail = (try { term size | get rows } catch { 0 }) - $TUI_HEIGHT_RESERVE
    if $avail < $TUI_HEIGHT_MIN { $wanted | into string } else { [$wanted $avail] | math min | into string }
}

def screen [title: string, kind: string, text: string, ...init: string]: nothing -> string {
    assert ($kind in [inputbox msgbox passwordbox]) $"screen: ($kind) takes more than a text, use dlg"
    # argv is readable by every process
    assert ($kind != "passwordbox" or ($init | is-empty)) "screen: a password handed to dialog as its prefill"
    let rows = if $kind in [inputbox passwordbox] { $TUI_INPUT_ROWS } else { $TUI_BOX_ROWS }
    dlg --title $title --no-collapse ...(flag insecure ($kind == "passwordbox")) $"--($kind)" $text (height $text $rows) (tui-width) ...$init
}

# Asks until check holds; a refused answer stays in the box, with invalid's reason for it above the question.
def ask [check: closure, invalid: closure, label: string, text: string, default: string]: nothing -> any {
    assert ($label | is-not-empty) "ask: a prompt without a label"
    if (assume) { return $default }
    mut note = ""
    mut prefill = $default

    loop {
        let answer = if (tui) {
            screen $label inputbox $"($note)($text)" $prefill
        } else {
            input $"($label) [($default)]: " | default --empty $default
        }
        if (do $check $answer) { return $answer }
        $note = $"(do $invalid $answer)\n\n"
        $prefill = $answer
        if not (tui) { log-warn $note }
    }
}

# A dialog menu, or without the tui the items listed and the answer read, the default on an empty line.
def menu [title: string, text: string, default: string, items: list<string>]: nothing -> string {
    let tags = $items | chunks 2 | each { first }
    assert (($items | length) mod 2 == 0) $"menu ($title): ($items | length) items, wants a label for each tag"
    assert ($default in $tags) $"menu ($title): the default ($default) is none of ($tags | str join ' ')"
    if (tui) { return (dlg --title $title --default-item $default --menu $text "0" (tui-width) "0" ...$items) }
    $items | chunks 2 | each {|i| print --stderr $"  ($i.0 | fill --width 16)($i.1)" } | ignore
    input $"($title) [($default)]: " | default --empty $default
}

def yes [title: string, text: string, --default-yes]: nothing -> bool {
    assert ($text | is-not-empty) $"yes ($title): a decision without its question"
    if (tui) {
        let default = if $default_yes { [] } else { [--defaultno] }
        # --stdout: else dialog draws into complete's pipe and the next enter answers a box never shown
        let status = (^dialog --backtitle $TUI_BACKTITLE --stdout --cr-wrap --title $title ...$default
            --yesno $text (height $text $TUI_BOX_ROWS) (tui-width) | complete).exit_code

        if $status > 1 { die (open $QUESTIONS).messages.aborted }
        $status == 0
    } else if $default_yes {
        not ((input $"($text) [Y/n] " | str lowercase) | str starts-with "n")
    } else {
        (input $"($text) [y/N] " | str lowercase) in [y yes]
    }
}

def ask-password [m: record, label: string, hint: string, empty_ok: bool]: nothing -> any {
    assert ($label | is-not-empty) "ask-password: a prompt without a label"
    if (assume) {
        if $empty_ok { return "" }
        die (text-fill $m.password_required {title: $label})
    }

    mut note = ""

    loop {
        let first = if (tui) { screen $label passwordbox $"($note)($hint)" } else { print --stderr $hint; input -s $"($label): " }

        if ($first | is-empty) {
            if $empty_ok { return "" }
            $note = $"($m.password_empty)\n\n"
            if not (tui) { die (text-fill $m.password_empty_plain {title: $label}) }
            continue
        }

        let second = if (tui) { screen $label passwordbox $m.password_again } else { print --stderr ""; input -s $m.password_again_plain }
        if not (tui) { print --stderr "" }
        if $first == $second { return $first }
        if not (tui) { die $m.password_mismatch_plain }
        $note = $"($m.password_mismatch)\n\n"
    }
}

def --wrapped in-target [root: string, ...cmd: string]: nothing -> nothing {
    assert ($cmd | is-not-empty) "in-target: no command"
    assert ($root == "" or ($root | str starts-with "/")) $"in-target: the root ($root) is not absolute"
    if ($root | is-empty) { ^($cmd | first) ...($cmd | skip 1) } else { ^arch-chroot $root ...$cmd }
}

def keyfile-escape [value: string]: nothing -> string {
    let escaped = $value | str replace --all '\' '\\' | str replace --all "\n" '\n' | str replace --all "\t" '\t' | str replace --all "\r" '\r'
    | str replace --regex '^ ' '\s'

    assert ($escaped !~ '[\n\r\t]') "keyfile-escape: the value would end its line in the keyfile"
    assert not ($escaped | str starts-with " ") "keyfile-escape: glib drops a leading space"
    $escaped
}

def default-route []: nothing -> record {
    ^ip -j -4 route show default | from json | get --optional 0 | default {}
}

# The default route's gateway as a home-gateways line: mac, address and dhcp server; the mac alone without a lease.
def home-gateway-line []: nothing -> any {
    let route = default-route
    if ($route.gateway? | is-empty) or ($route.dev? | is-empty) { return null }
    ^ping -c 1 -W $PING_TIMEOUT_S -I $route.dev $route.gateway | complete | ignore
    let mac = ^ip -j neigh show $route.gateway dev $route.dev | from json | get --optional 0.lladdr | default "" | str lowercase
    if not ($mac =~ $MAC_PATTERN) { return null }
    let ifindex = file-trim $"/sys/class/net/($route.dev)/ifindex"
    let lease = try { open --raw ($NETWORKD_LEASES | path join $ifindex) } catch { "" }
    let server = $lease | parse --regex '(?m)^SERVER_ADDRESS=(?<id>\S+)$' | get --optional 0.id

    let line = if $server == null { $mac } else { $"($mac) ($route.gateway) ($server)" }
    assert (($line | split row " " | length) in [1 3]) $"home-gateway-line: '($line)' is neither a mac nor mac, address and server"
    $line
}

def home-ssid []: nothing -> string {
    let dev = default-route | get --optional dev | default ""
    if ($dev | is-empty) or (which iw | is-empty) { return "" }
    ^iw dev $dev link | complete | get stdout | lines | parse --regex '^\s*SSID: (?<ssid>.*)$' | get --optional 0.ssid | default ""
}

def mirrors-rank []: nothing -> nothing {
    assert ($MIRROR_RANKED_MIN <= $MIRROR_KEEP) $"mirrors-rank: ($MIRROR_KEEP) kept mirrors never reach the ($MIRROR_RANKED_MIN) wanted"
    assert ($MIRROR_KEEP <= $MIRROR_CANDIDATES) $"mirrors-rank: keeps ($MIRROR_KEEP) of ($MIRROR_CANDIDATES) candidates"
    if not ("/run/archiso" | path exists) or (which reflector | is-empty) { return }

    wait-until $REFLECTOR_WAIT 1sec {
        (^systemctl show -p ActiveState --value reflector.service | complete | get stdout | str trim) != "activating"
    } | ignore

    ^systemctl stop reflector.service | complete | ignore
    let country = try { ^curl -fsS -m $GEO_TIMEOUT_S https://www.cloudflare.com/cdn-cgi/trace | lines | parse "loc={loc}" | get 0.loc } catch { "" }
    log-info $"ranking mirrors by download rate(if ($country | is-empty) { '' } else { $' in ($country)' })"
    let tmp = mktemp --directory
    mut ranked: any = null

    for scope in ([$country worldwide] | where $it != "") {
        let where = if $scope == "worldwide" { [] } else { [--country $scope] }
        let run = command-stream reflector [
            reflector --verbose --protocol https --age $MIRROR_AGE_H --latest $MIRROR_CANDIDATES --fastest $MIRROR_KEEP
            --connection-timeout $GEO_TIMEOUT_S --download-timeout $MIRROR_DOWNLOAD_TIMEOUT_S ...$where --save ($tmp | path join list)
        ] $REFLECTOR_TIMEOUT

        if $run.exit_code != 0 { continue }
        let rates = $run.output | lines | parse --regex '(?<url>\S+)\s+(?<rate>[\d.]+) KiB/s' | where {|r| ($r.rate | into float) > 0 }

        let servers = open --raw ($tmp | path join list) | lines | where ($it | str starts-with "Server") | each {|line|
            let url = $line | split row " " | last | str replace '$repo/os/$arch' ""
            $rates | where url == $url | get --optional 0 | if $in == null { null } else { {server: $line, rate: ($in.rate | into float)} }
        } | compact

        if ($servers | length) >= $MIRROR_RANKED_MIN {
            $ranked = {scope: $scope, servers: $servers}
            break
        }
    }

    rm --recursive --force $tmp

    if $ranked == null {
        log-warn "mirror ranking failed, keeping the iso's list"
        return
    }

    let fallback = open --raw $MIRRORLIST | lines | where ($it | str starts-with "Server") and $it not-in $ranked.servers.server

    [$"# ranked by dot internal bootstrap (date now | format date '%F'): the fastest https mirrors \(($ranked.scope)\) by download rate"]
    | append $ranked.servers.server | append ["" "# the list before ranking, the fallback"] | append $fallback
    | to text | save --force $MIRRORLIST

    let urls = $ranked.servers.server | each { split row " " | last }

    let info = ^reflector --info --protocol https | complete | get stdout | split row "\n\n" | each {|block|
        let url = $block | lines | where ($it | str starts-with "https:") | get --optional 0
        let country = $block | lines | parse --regex '^country\s+:\s*(?<c>.*)$' | get --optional 0.c
        {url: $url, country: $country}
    } | where url != null and country != null and country != ""

    let order = $urls | each {|u| $info | where url == $u | get --optional 0.country } | compact | uniq
    if ($order | is-not-empty) { $"($order | str join ',')\n" | save --force $MIRROR_COUNTRIES }
    $ranked.servers | each {|s|
        log-info $"  ($s.rate | math round | fill --alignment right --width 8) KiB/s  ($s.server | str substring 9..)"
    } | ignore
    log-info $"($ranked.servers | length) mirrors ranked \(($ranked.scope)\), countries: ($order | str join ',')"
}

def user-setup [c: record]: nothing -> nothing {
    assert ($c.target_root in ["" $MOUNT]) $"user-setup: ($c.target_root) is neither this system nor the install's mount"
    assert ($c.username | is-not-empty) "user-setup: no login name"
    assert ($c.user_password | is-not-empty) $"user-setup: ($c.username) would get an empty password"
    assert ($c.repo | path join scripts dot.nu | path exists) $"user-setup: ($c.repo) is no checkout to seed the login from"

    let root = $c.target_root
    let home = $"($root)/home/($c.username)"
    let repo_copy = $home | path join projects arch-dotfiles

    if not (in-target-ok $root id -u $c.username) {
        in-target $root useradd -m --skel $EMPTY_SKEL -G wheel -s $LOGIN_SHELL $c.username
    } else {
        # a login the system already had (a WSL distro's) joins wheel too, or the sudoers drop-in grants it nothing
        in-target $root usermod -aG wheel $c.username
    }

    $"($c.username):(one-line $c.user_password 'user password')\n" | in-target-input $root chpasswd
    in-target $root passwd -l root
    if ($c.root_password | is-not-empty) { $"root:(one-line $c.root_password 'root password')\n" | in-target-input $root chpasswd }
    # sudo skips a drop-in named with a dot, so this one is checked before it can lock anyone out
    let sudoers = $"($root)/etc/sudoers.d/10-wheel"
    ^install -Dm440 ($c.repo | path join configs base pam config 10-wheel) $"($sudoers).new"
    if not (in-target-ok $root visudo -cqf /etc/sudoers.d/10-wheel.new) { die "the wheel sudoers drop-in does not parse" }
    mv --force $"($sudoers).new" $sudoers

    if not ($repo_copy | path exists) {
        mkdir ($repo_copy | path dirname)
        ^cp -a $c.repo $repo_copy
    }

    let local = $"($root)($PLATFORM_LOCAL_FILES.0)"
    let local_options = $"($root)($PLATFORM_LOCAL_FILES.1)"

    if $c.generic {
        mkdir ($local | path dirname)
        let facts = if $c.secure_boot == "own" { {facts: {secure_boot_own_keys: true}} } else { {} }
        let kind = if $c.form_factor in ["" wsl] { {} } else { {form_factor: $c.form_factor} }

        {hostname: $c.hostname} | merge $kind | merge {groups: $c.groups} | merge $facts | to nuon --indent 4 | save --force $local
        let options = $c.options | merge (if $c.secure_boot == "off" { {$SBCTL_MODULE: {enable: false}} } else { {} })

        if ($options | is-not-empty) {
            let kept = if ($local_options | path exists) { open $local_options } else { {} }
            $kept | merge deep $options | to nuon --indent 4 | save --force $local_options
        }

        rm --force $"($root)($PLATFORM_NAME_FILE)"
    } else {
        rm --force $local
        mkdir ($"($root)($PLATFORM_NAME_FILE)" | path dirname)
        $"($c.platform)\n" | save --force $"($root)($PLATFORM_NAME_FILE)"
    }

    let profile = $home | path join .config dotfiles profile.nuon
    if ($c.profile_file | is-not-empty) and not ($profile | path exists) { profile-copy $c.repo $c.profile | ^install -Dm644 /dev/stdin $profile }
    profile-owner-grant $c.username (profile-file-capabilities $c.profile_file) $root

    if ($c.ssh_key | is-not-empty) {
        let keys = $home | path join .ssh authorized_keys
        mkdir ($keys | path dirname)
        ^chmod 700 ($keys | path dirname)
        $"($c.ssh_key)\n" | save --force $keys
        ^chmod 600 $keys
    }

    try {
        system-pack $c.repo | system-unpack $"($root)($SYSTEM_REPO)" (^git -C $c.repo rev-parse HEAD | str trim)
    } catch {|e|
        die $"cannot seed the root copy ($root)($SYSTEM_REPO): ($e.msg)"
    }
    login-seed $home $c.username
    in-target $root chown -R $"($c.username):($c.username)" $"/home/($c.username)"
}

# Before the first apply: `dot` on PATH and no zsh newuser wizard; the apply takes both files over.
def login-seed [home: path, user: string]: nothing -> nothing {
    assert equal ($home | path basename) $user $"login-seed: ($home) is not ($user)'s home"
    assert ($home | str starts-with "/") $"login-seed: ($home) is not absolute"
    let bin = $home | path join .local bin
    mkdir $bin
    let dot = $bin | path join dot
    if not ($dot | path exists --no-symlink) { ^ln -s $"/home/($user)/projects/arch-dotfiles/scripts/dot.nu" $dot }
    let zshenv = $home | path join .zshenv
    let zshenv_seed = "ZDOTDIR=$HOME/.config/zsh\ntypeset -U path\npath=(\"$HOME/.local/bin\" $path)\n"
    if not ($zshenv | path exists) { $zshenv_seed | save $zshenv }
    let zshrc = $home | path join .config zsh .zshrc
    mkdir ($zshrc | path dirname)
    if not ($zshrc | path exists) { "" | save $zshrc }
}

def --wrapped in-target-ok [root: string, ...cmd: string]: nothing -> bool {
    (do { in-target $root ...$cmd } | complete).exit_code == 0
}

def --wrapped in-target-input [root: string, ...cmd: string]: string -> nothing {
    let text = $in
    assert ($cmd | is-not-empty) "in-target-input: no command to read the text"
    if ($root | is-empty) { $text | ^($cmd | first) ...($cmd | skip 1) } else { $text | ^arch-chroot $root ...$cmd }
}

def iwd-get [text: string, section: string, key: string]: nothing -> string {
    assert ($section !~ '[\[\]]') $"iwd-get: ($section) carries its brackets, no header matches"
    assert not ($key | str contains "=") $"iwd-get: the key ($key) holds the separator"
    $text | lines | reduce --fold {in: false, value: ""} {|l, acc|
        if ($l | str starts-with "[") {
            $acc | update in (($l | str trim) == $"[($section)]")
        } else if $acc.in and ($l | str starts-with $"($key)=") {
            $acc | update value ($l | str substring ($key | str length | $in + 1)..)
        } else { $acc }
    } | get value
}

def wifi-sae-only []: nothing -> list<string> {
    if (which iw | is-empty) { return [] }

    ls /sys/class/net | get name | where { path join wireless | path exists } | path basename | each {|dev|
        ^iw dev $dev scan dump | complete | get stdout | split row --regex '(?m)^BSS ' | each {|bss|
            let ssid = $bss | lines | parse --regex '^\s*SSID: (?<s>.*)$' | get --optional 0.s
            let akm = $bss | lines | parse --regex 'Authentication suites: (?<a>.*)$' | get a | str join " " | split row " "
            if $ssid != null and "SAE" in $akm and "PSK" not-in $akm { $ssid }
        } | compact
    } | flatten | uniq
}

# The [802-1x] block for an iwd enterprise network, server validation mandatory so no rogue AP gets the credentials.
def wifi-eap-section [text: string, name: string]: nothing -> list<string> {
    assert not ($name | str contains "/") $"wifi-eap-section: ($name) would leave ($NM_CERTS)"
    let method = iwd-get $text Security EAP-Method | str lowercase
    let method_key = {|suffix| iwd-get $text Security $"EAP-($method | str uppercase)-($suffix)" }
    let outer = iwd-get $text Security EAP-Identity
    let ca = do $method_key CACert
    let ca_own = if ($ca | is-not-empty) and $ca != $CA_BUNDLE and ($ca | path exists) { $NM_CERTS | path join $"($name).pem" }

    if $ca_own != null {
        mkdir ($MOUNT + $NM_CERTS)
        cp $ca ($MOUNT + $ca_own)
    }

    # NetworkManager phase2-auth takes a bare token (pap, mschapv2), iwd stores Tunneled-PAP: strip the prefix
    let phase2_method = do $method_key Phase2-Method | str lowercase | str replace --regex '^tunneled-' ''

    let keys = [
        [key value];
        [identity (do $method_key Phase2-Identity | default --empty $outer)]
        [anonymous-identity $outer]
        [password (do $method_key Phase2-Password)]
        [phase2-auth $phase2_method]
        [domain-suffix-match (do $method_key ServerDomainMask)]
    ]

    ["" "[802-1x]" $"eap=($method)"]
        | append ($keys | where value != "" | each { $"($in.key)=(keyfile-escape $in.value)" })
        | append (if $ca_own != null { [$"ca-cert=($ca_own)"] } else { ["system-ca-certs=true"] })
}

def wifi-carry [c: record]: nothing -> nothing {
    let sae_only = wifi-sae-only

    for f in (glob /var/lib/iwd/*.{psk,open,8021x}) {
        let name = $f | path parse | get stem
        let kind = $f | path parse | get extension
        let open = $kind == "open"
        let enterprise = $kind == "8021x"
        let ssid = if ($name | str starts-with "=") { $name | str substring 1.. | decode hex | decode utf-8 } else { $name }
        let text = open --raw $f
        let psk = iwd-get $text Security Passphrase | default --empty (iwd-get $text Security PreSharedKey)

        if not $open and not $enterprise and ($psk | is-empty) { continue }
        let eap = if $enterprise { wifi-eap-section $text $name } else { [] }

        # the server domain is mandatory: without domain-suffix-match any AP broadcasting the SSID is trusted
        if $enterprise and not ($eap | any {|l| $l | str starts-with "domain-suffix-match=" }) {
            log-warn $"($ssid): enterprise network without a server domain, not carried"
            continue
        }

        let security = if $open { [] } else if $enterprise {
            ["" "[wifi-security]" "key-mgmt=wpa-eap"] ++ $eap
        } else {
            let mgmt = if $ssid in $sae_only and ($psk | str length) != $WPA_PSK_HEX_LENGTH { "sae" } else { "wpa-psk" }
            ["" "[wifi-security]" $"key-mgmt=($mgmt)" $"psk=(keyfile-escape $psk)"]
        }

        let hidden = if (iwd-get $text Settings Hidden) == "true" { ["hidden=true"] } else { [] }
        let mac = if $c.home_gateway != null and $ssid == $c.home_ssid { ["cloned-mac-address=permanent"] } else { [] }
        let bytes = $ssid | encode utf-8 | chunks 1 | each {|b| $"($b | into int);" } | str join
        let file = $"($MOUNT)/etc/NetworkManager/system-connections/($name).nmconnection"

        mkdir ($file | path dirname)

        (["[connection]" $"id=(keyfile-escape $ssid)" "type=wifi" "" "[wifi]" $"ssid=($bytes)"] ++ $mac ++ $hidden ++ $security
            ++ ["" "[ipv4]" "method=auto" "" "[ipv6]" "method=auto"])
        | to text | save --force $file

        ^chmod 600 $file
    }
}

def xkb-vars [keymap: string]: nothing -> list<string> {
    let row = if ($KBD_MODEL_MAP | path exists) {
        open --raw $KBD_MODEL_MAP | lines | parse --regex '^(?<console>\S+)\s+(?<layout>\S+)\s+\S+\s+(?<variant>\S+)'
        | where console == $keymap | get --optional 0
    }

    if $row == null { return [] }
    [$"XKBLAYOUT=($row.layout)"] ++ (if $row.variant == "-" { [] } else { [$"XKBVARIANT=($row.variant)"] })
}

def target-system [c: record, root_uuid: string]: nothing -> nothing {
    let t = {|path| $"($MOUNT)($path)" }
    ^ln -sf $"/usr/share/zoneinfo/($c.timezone)" (do $t /etc/localtime)
    in-target $MOUNT hwclock --systohc
    let locale_rx = $c.locale | str replace --all --regex '([.^$*+?()\[\]{}|\\])' '\$1'
    open --raw (do $t /etc/locale.gen) | str replace --regex --multiline $"^#\(($locale_rx) \)" '$1' | save --force (do $t /etc/locale.gen)
    in-target $MOUNT locale-gen
    $"LANG=($c.locale)\n" | save --force (do $t /etc/locale.conf)
    [$"KEYMAP=($c.keymap)"] ++ (xkb-vars $c.keymap) | to text | save --force (do $t /etc/vconsole.conf)
    $"($c.hostname)\n" | save --force (do $t /etc/hostname)
    $"127.0.0.1 localhost\n::1 localhost\n127.0.1.1 ($c.hostname)\n" | save --force (do $t /etc/hosts)
    mkdir (do $t /etc/kernel)
    let root = if $c.encrypt { $"rd.luks.name=($root_uuid)=($LUKS_NAME) root=/dev/mapper/($LUKS_NAME)" } else { $"root=UUID=($root_uuid)" }
    $"($root) rootflags=subvol=@ ($CMDLINE_TAIL)\n" | save --force (do $t /etc/kernel/cmdline)
    let hooks = $HOOKS | where $c.encrypt or $it != "sd-encrypt" | str join " " | $"HOOKS=\(($in)\)"
    open --raw (do $t /etc/mkinitcpio.conf) | str replace --regex --multiline '^HOOKS=.*$' $hooks | save --force (do $t /etc/mkinitcpio.conf)
    mkdir (do $t $HOSTNAME_DROPIN | path dirname)
    "FILES+=(/etc/hostname)\n" | save --force (do $t $HOSTNAME_DROPIN)

    if $c.encrypt {
        ^cp ($c.repo | path join configs base boot luks config crypto-modules.conf) (do $t $LUKS_CRYPTO_DROPIN)
    }

    for preset in (glob (do $t /etc/mkinitcpio.d/*.preset)) {
        let pkgbase = $preset | path parse | get stem
        open --raw $preset | lines | where not ($it =~ '^#?default_(image|uki|cmdline)=')
        | each { str replace --regex '^PRESETS=.*' "PRESETS=('default')" }
        | append [$"default_uki=\"/boot/EFI/Linux/arch-($pkgbase).efi\"" 'default_cmdline="/etc/kernel/cmdline"']
        | collect | to text | save --force $preset
        rm --force (do $t $"/boot/initramfs-($pkgbase).img") (do $t $"/boot/initramfs-($pkgbase)-fallback.img")
    }

    mkdir (do $t /boot/EFI/Linux)
    in-target $MOUNT mkinitcpio -P
    # mkinitcpio exits 0 on a preset it cannot read, and systemd-boot then offers nothing to boot
    if (glob (do $t /boot/EFI/Linux/*.efi) | is-empty) { die "mkinitcpio built no UKI in /boot/EFI/Linux" }
    in-target $MOUNT systemctl enable NetworkManager.service NetworkManager-wait-online.service systemd-timesyncd.service
    in-target $MOUNT bootctl install --esp-path=/boot --variables=yes
    mkdir (do $t /etc/systemd)
    zram-config-render $c | save --force (do $t /etc/systemd/zram-generator.conf)
}

# base/zram's zram-generator.conf, so the first boots swap to zram before its system verb renders the same file.
export def zram-config-render [c: record]: nothing -> string {
    let dir = $c.repo | path join configs $ZRAM_MODULE
    let read = '$options | items {|key, spec| [$key $spec.default] } | into record | to nuon'
    let defaults = ^(nu-bin) --no-config-file -I $LIB_DIR -c $"use ($dir | to nuon) [options]; ($read)" | from nuon
    let cfg = $defaults | merge ($c.options | get --optional $ZRAM_MODULE | default {})

    open --raw ($dir | path join config zram-generator.conf) | text-render {SIZE: $cfg.size, COMPRESSION_ALGORITHM: $cfg.compression_algorithm}
}

def boot-next-installed [esp: string]: nothing -> nothing {
    if (which efibootmgr | is-empty) { return }
    let partuuid = ^lsblk -dno PARTUUID $esp | str trim | str lowercase

    let entry = ^efibootmgr -v | complete | get stdout | lines
        | parse --regex '^Boot(?<num>[0-9A-Fa-f]{4})\*?\s+Linux Boot Manager\s(?<path>.*)$'
        | where {|b| ($partuuid | is-not-empty) and ($b.path | str lowercase | str contains $partuuid) } | get --optional 0.num

    if $entry == null { log-warn "no firmware entry for the new ESP, remove the stick before the next boot"; return }
    ^efibootmgr --quiet --bootnext $entry
}

# A watcher's (dot test) proof the install reached its end, so the power-off that follows is no crash.
def report-bootstrap-ok []: nothing -> nothing {
    let report = env-or BOOTSTRAP_REPORT
    if $report == "" { return }
    report-beacon-send $report bootstrap-ok
}

def stage-arm [c: record, root_uuid: string]: nothing -> nothing {
    mkdir ($"($MOUNT)($STAGE_NEXT)" | path dirname)
    "install\n" | save --force $"($MOUNT)($STAGE_NEXT)"
    if $c.encrypt { $"/dev/disk/by-uuid/($root_uuid)\n" | save --force $"($MOUNT)($STAGE_LUKS_DEVICE)" }
    let report = env-or BOOTSTRAP_REPORT
    if $report != "" { $"($report)\n" | save --force $"($MOUNT)($STAGE_REPORT)" }
    let stage_sudoers = $"($MOUNT)($STAGE_SUDOERS_DROPIN)"
    stage-sudoers $c.username | save --force $"($stage_sudoers).new"
    ^chmod 440 $"($stage_sudoers).new"
    if not (in-target-ok $MOUNT visudo -cqf $"($STAGE_SUDOERS_DROPIN).new") { die "the stage sudoers drop-in does not parse" }
    mv --force $"($stage_sudoers).new" $stage_sudoers
    $"($STAGE_ESP_RUNNING)\n" | save --force $"($MOUNT)($STAGE_ESP_MARKER)"
    let checkout = $"/home/($c.username)/projects/arch-dotfiles"

    [
        "[Unit]" "Description=arch-dotfiles install chain (dot internal stage)" "Wants=network-online.target"
        "After=network-online.target" $"ConditionPathExists=($STAGE_NEXT)" "" "[Service]" "Type=exec"
        $"User=($c.username)" "PAMName=login" $"WorkingDirectory=($checkout)" "ExecStartPre=-/usr/bin/nm-online -q -t 120"
        $"ExecStart=/usr/bin/nu --no-config-file ($checkout)/scripts/dot.nu internal stage" "StandardOutput=tty"
        "TimeoutStartSec=infinity" "" "[Install]" "WantedBy=multi-user.target"
    ] | to text | save --force $"($MOUNT)($STAGE_UNIT)"

    in-target $MOUNT systemctl enable dotfiles-stage.service
}

def on-archiso []: nothing -> bool {
    ("/run/archiso" | path exists) and (open --raw /proc/cmdline | str contains "archisobasedir=")
}

def on-wsl []: nothing -> bool {
    open --raw /proc/sys/kernel/osrelease | str lowercase | str contains microsoft
}

def platform-names [repo: path]: nothing -> list<string> {
    let names = platform-files $repo | each { path parse | get stem }
    assert ($names | is-not-empty) $"platform-names: no platform under ($repo)"
    assert ($PLATFORM_NEW not-in $names) $"platform-names: a platform file named ($PLATFORM_NEW), which stands for any other machine"
    $names
}

def platform-items [e: record, c: record]: nothing -> list<string> {
    let fixed = platform-names $c.repo | where $it not-in $e.hidden | each {|p|
        let raw = open ($c.repo | path join platforms $"($p).nuon")
        {name: $p, form_factor: ($raw.form_factor? | default ""), label: ($raw.label? | default "")}
    } | where {|p| ($p.form_factor == "wsl") == $c.host_wsl } | each {|p|
        [$p.name ($p.label | default --empty ($e.form_factors | get --optional $p.form_factor | default $p.form_factor))]
    } | flatten

    # the generic choices first: a named platform is one person's machine
    let items = (options-items $e $c) ++ $fixed
    let tags = $items | chunks 2 | each { first }
    assert equal ($tags | uniq) $tags $"platform-items: ($tags | str join ' ') offers one machine twice"
    $items
}

# The profiles/<picked> name and its capabilities; custom has none and copies no file.
export def bootstrap-profile-resolve [repo: path, e: record, picked: string]: nothing -> record {
    assert ($picked | is-not-empty) "bootstrap-profile-resolve: no profile picked"
    if $picked == $PROFILE_CUSTOM { return {profile: $PROFILE_CUSTOM, profile_file: "", capabilities: []} }
    let names = profile-names $repo
    assert ($PROFILE_CUSTOM not-in $names) $"bootstrap-profile-resolve: a profile file named ($PROFILE_CUSTOM), which stands for none"
    if $picked not-in $names { die (text-fill $e.invalid {value: $picked, choices: ($names ++ $e.options.value)}) }
    let file = profile-file $repo $picked
    assert ($file | path exists) $"bootstrap-profile-resolve: ($picked) is listed, its file ($file) is missing"
    {profile: $picked, profile_file: $file, capabilities: (profile-file-capabilities $file)}
}

# The picked platform; custom with BOOTSTRAP_SERVER=1 becomes server, both generic (no platforms/ file).
export def bootstrap-platform-resolve [repo: path, e: record, picked: string, wsl: bool]: nothing -> record {
    assert ($PLATFORM_NEW not-in $e.hidden) $"bootstrap-platform-resolve: ($PLATFORM_NEW) is hidden, no refusal would offer it"
    assert ($picked | is-not-empty) "bootstrap-platform-resolve: no machine picked"
    let server_flag = env-or BOOTSTRAP_SERVER
    if $server_flag not-in ["" "0" "1"] { die (text-fill (open $QUESTIONS).messages.flag_invalid {env: BOOTSTRAP_SERVER, value: $server_flag}) }
    let name = if $picked == $PLATFORM_NEW and $server_flag == "1" { $SERVER } else { $picked }
    if $name == $SERVER and $wsl { die $e.invalid_wsl }
    if $name in [$PLATFORM_NEW $SERVER] { return {platform: $name, generic: true, server: ($name == $SERVER)} }
    let names = platform-names $repo
    if $name not-in $names { die (text-fill $e.invalid {value: $name, choices: (($names | where $it not-in $e.hidden) ++ $e.options.value)}) }
    {platform: $name, generic: false, server: false}
}

# A zone /etc/localtime can point at: a TZif file, never a region dir (Europe) or a data file (leapseconds).
export def timezone-known [zone: string, root: path = /usr/share/zoneinfo]: nothing -> bool {
    assert not ($zone | str starts-with "/") $"timezone-known: the zone ($zone) would leave ($root)"
    assert ($root | str starts-with "/") $"timezone-known: the zone root ($root) is not absolute"
    let file = $root | path join $zone
    if ($file | path type) != file { return false }
    try { (open --raw $file | bytes at 0..<4) == 0x[545A6966] } catch { false }
}

export def answer-valid [e: record, value: string, c: record]: nothing -> bool {
    if ($value | is-empty) and ($e.empty_ok? | default false) { return true }
    if $e.pattern? != null and $value !~ $e.pattern { return false }

    match $e.id {
        # no other named platform's name; a server may be called server
        "hostname" => ($value not-in ($c.platforms | where $it != $c.platform))
        "timezone" => (timezone-known $value)
        "locale" => ($value in (open --raw /etc/locale.gen | lines | each { str replace --regex '^#' '' | split row " " | first }))
        "keymap" => (succeeds loadkeys $value)
        _ => true
    }
}

export def answer-invalid-text [m: record, e: record, value: string, c: record, choices: list<string> = []]: nothing -> string {
    let filled = {value: $value, choices: $choices, pattern: ($e.pattern? | default "")}
    text-fill (if $e.invalid? != null { $e.invalid } else { $m.not_valid }) ($c | merge $filled)
}

def answer-invalid [e: record, value: string, c: record, choices: list<string> = []]: nothing -> nothing {
    die (answer-invalid-text (open $QUESTIONS).messages $e $value $c $choices)
}

def answer-text [m: record, e: record, c: record]: nothing -> string {
    let default = if ($e.default? | describe | str starts-with "record") { $e.default | get --optional $c.platform } else { $e.default? }
    let given = env-or $e.env

    let value = if ($given | is-not-empty) { $given } else if (assume) {
        if $default == null { die (text-fill $m.required $e) }
        $default
    } else {
        ask {|v| answer-valid $e $v $c } {|v| answer-invalid-text $m $e $v $c } (text-fill $e.title $c) (text-fill $e.text $c) ($default | default "")
    }

    if not (answer-valid $e $value $c) { answer-invalid $e $value $c }

    $value
}

def answer-flag [m: record, e: record, c: record]: nothing -> bool {
    assert equal ($e.default | describe) bool $"answer-flag ($e.id): the default ($e.default) is no bool"
    let value = env-or $e.env | if ($in | is-not-empty) { $in } else if (assume) { if $e.default { "1" } else { "0" } } else {
        if (yes (text-fill $e.title $c) (text-fill $e.text $c) --default-yes=$e.default) { "1" } else { "0" }
    }

    if $value not-in ["0" "1"] { die (text-fill $m.flag_invalid {env: $e.env, value: $value}) }
    $value == "1"
}

# The question's default: its first default_when entry whose when holds, else default.
export def question-default [e: record, c: record]: nothing -> any {
    $e.default_when? | default [] | where {|d| when-holds $d.when $c } | get --optional 0.value | default $e.default?
}

def answer-menu [e: record, c: record]: nothing -> string {
    let items = options-items $e $c
    let default = question-default $e $c
    assert ($default in $e.options.value) $"answer-menu ($e.id): the default ($default) is no option"

    let value = env-or $e.env | if ($in | is-not-empty) or (assume) { $in | default --empty $default } else {
        menu (text-fill $e.title $c) (text-fill $e.text $c) $default $items
    }

    let values = $e.options.value | uniq
    if $value not-in $values { die (text-fill $e.invalid {value: $value, choices: ($values | str join ", ")}) }

    $value
}

# BOOTSTRAP_KEYMAP answers; BOOTSTRAP_KEYMAP_DEFAULT (the iso stub's Wi-Fi password keymap) only preselects
def answer-keymap [m: record, e: record, c: record]: nothing -> string {
    assert ($e.other.value not-in $e.options.value) $"answer-keymap: ($e.other.value) names a keymap and the way to type one"
    let valid = {|k| answer-valid $e $k $c }
    let invalid = {|k| answer-invalid-text $m $e $k $c }
    let given = env-or $e.env
    let preset = $env.BOOTSTRAP_KEYMAP_DEFAULT? | default --empty $e.default
    let listed = $preset in $e.options.value

    let keymap = if ($given | is-not-empty) { $given } else if not (tui) { ask $valid $invalid $e.other.title "" $preset } else {
        let picked = menu $e.title $e.text (if $listed { $preset } else { $e.other.value }) ((options-items $e $c) ++ [$e.other.value $e.other.label])
        if $picked != $e.other.value { $picked } else { ask $valid $invalid $e.other.title $e.other.text (if $listed { "" } else { $preset }) }
    }

    if not (do $valid $keymap) { answer-invalid $e $keymap $c }

    $keymap
}

def answer-password [m: record, e: record, c: record]: nothing -> string {
    env-or $e.env | if ($in | is-not-empty) { $in } else {
        ask-password $m (text-fill $e.title $c) (text-fill $e.text $c) ($e.empty_ok? | default false)
    }
}

def answer-profile [e: record, c: record]: nothing -> record {
    let given = env-or $e.env

    let picked = if ($given | is-not-empty) { $given } else if (assume) { $e.default } else {
        let named = profile-names $c.repo | each {|stem|
            let p = open (profile-file $c.repo $stem)
            [$stem (text-fill $e.file_label {name: ($p.name? | default $stem), capabilities: ($p.capabilities? | default [] | str join ", ")})]
        } | flatten

        menu $e.title $e.text $e.default ($named ++ (options-items $e $c))
    }

    bootstrap-profile-resolve $c.repo $e $picked
}

def answer-platform [e: record, c: record]: nothing -> record {
    let given = [$c.platform_arg (env-or $e.env)] | where $it != "" | get --optional 0
    let picked = if $given != null { $given } else if (assume) { $e.default } else { menu $e.title $e.text $e.default (platform-items $e $c) }
    bootstrap-platform-resolve $c.repo $e $picked $c.host_wsl
}

export def answer-groups [e: record, c: record]: nothing -> list<string> {
    let universe = platform-groups-all $c.repo
    assert ($e.required in $universe) $"answer-groups: the required group ($e.required) has no dir under configs"
    assert (not $c.server or ($c.groups | is-not-empty)) "answer-groups: a server keeps its template's groups, and there are none"
    let required = {required: $e.required}
    # the desktop basics on a first walk; a review re-walk carries the prior selection so its choices survive
    let preset = $e.default? | default [] | where $it in $universe

    let chosen = if $c.server { $c.groups } else if (env-or $e.env | is-not-empty) {
        env-or $e.env | split row --regex '\s+' | where $it != ""
    } else if (assume) { $preset } else if (tui) {
        let items = $universe | where $it != $e.required | each {|g|
            let label = $e.options | where value == $g | get --optional 0.label | default ""
            [$g $label (if $g in $preset { "on" } else { "off" })]
        } | flatten

        dlg --title $e.title --separate-output --checklist (text-fill $e.text $required) "0" (tui-width) "0" ...$items | lines
    } else {
        print --stderr (text-fill $e.plain $required)
        $universe | enumerate | each { print --stderr $"  ($in.index + 1)  (if $in.item in $preset { '*' } else { ' ' }) ($in.item)" } | ignore
        let toggled = input $e.plain_prompt | split row " " | where $it != ""
        $universe | enumerate | where {|g| ($g.item in $preset) != (($g.index + 1 | into string) in $toggled) } | get item
    }

    let groups = [$e.required] ++ ($chosen | where $it != $e.required)
    let unknown = $groups | where {|g| ($g | path split | first) not-in $universe }

    if ($unknown | is-not-empty) { answer-invalid $e ($unknown | first) $c $universe }

    $groups
}

# The live pacman.conf: its Required [lsck0] fails every sync with the lab down, so it goes; a homelab one dies.
export def pacman-conf-lsck0 [conf: string, homelab: bool, reachable: closure]: nothing -> string {
    if not ($conf | str contains $"\n($LSCK0_SECTION)") or (do $reachable) { return $conf }
    if $homelab {
        die ("the homelab mirror (mirror.lsck0.dev) does not answer: this machine's install needs its [lsck0] repo; "
            + "retry once the lab is up")
    }

    log-warn "the homelab mirror does not answer: installing without its [lsck0] repo"
    $conf | lsck0-drop
}

# The live pacman.conf with the installed system's ParallelDownloads (an iso ships 5), for pacstrap.
export def pacman-conf-parallel [conf: string, repo: path]: nothing -> string {
    let line = open --raw ($repo | path join $PACMAN_CONF_REPO) | lines | where $it =~ '^ParallelDownloads\s*=' | first
    if ($conf =~ $PARALLEL_DOWNLOADS) {
        $conf | str replace --regex $PARALLEL_DOWNLOADS $line
    } else {
        $conf | str replace --regex '(?m)^\[options\]$' $"[options]\n($line)"
    }
}

# The install chain's state an ESP marker records: "" for none, "running", or "stopped" once it stopped and was disarmed.
export def stage-marker-state [marker: path]: nothing -> string {
    if not ($marker | path exists) { return "" }
    if (open --raw $marker | lines | get --optional 0) == $STAGE_ESP_STOPPED { "stopped" } else { "running" }
}

# The install chain's state on the disk's ESP, as stage-marker-state.
def stage-in-progress [disk: string]: nothing -> string {
    assert ($disk | is-not-empty) "stage-in-progress: no disk, lsblk would list them all"
    let esps = ^lsblk -J -lnpo NAME,TYPE,FSTYPE $disk | from json | get blockdevices | where type == part and fstype == vfat | get name
    let dir = mktemp --directory

    let found = $esps | each {|p|
        if not (succeeds mount -o ro $p $dir) { return "" }
        let state = stage-marker-state ($dir | path join ($STAGE_ESP_MARKER | path basename))
        ^umount $dir | complete | ignore
        $state
    } | where $it != ""

    rm --recursive --force $dir

    $found | first | default ""
}

def disk-release [disk: string]: nothing -> nothing {
    assert ($disk | is-not-empty) "disk-release: no disk, lsblk would list them all and each would be closed"
    let devs = ^lsblk -J -lnpo NAME,TYPE,MOUNTPOINTS $disk | from json | get blockdevices
    $devs | where {|d| "[SWAP]" in ($d.mountpoints | compact) } | each { ^swapoff $in.name | complete } | ignore

    if (which pvs | is-not-empty) {
        ^pvs --noheadings -o pv_name,vg_name | lines | parse --regex '^\s*(?<pv>\S+)\s+(?<vg>\S+)' | where pv in $devs.name
        | get vg | uniq | each { ^vgchange -an $in | complete } | ignore
    }

    $devs | reverse | each {|d|
        if $d.type == "crypt" { ^cryptsetup close $d.name | complete } else if ($d.type | str starts-with "raid") { ^mdadm --stop $d.name | complete }
    } | ignore
}

def disk-model [disk: string]: nothing -> string {
    ^lsblk -dno SIZE,MODEL $disk | str trim | str replace --all --regex '\s+' ' '
}

def answer-disk [m: record, e: record, c: record]: nothing -> record {
    let disks = ^lsblk -J -dnpo NAME,TYPE,RM | from json | get blockdevices
        | where type == disk and rm == false and not ($it.name =~ 'zram|loop') | get name

    let disk = env-or $e.env | if ($in | is-not-empty) { $in } else if ($disks | is-empty) {
        die $e.none
    } else if (assume) {
        die (text-fill $e.several {choices: ($disks | str join " ")})
    } else if ($disks | length) == 1 { $disks.0 } else if (tui) {
        menu $e.title $e.text $disks.0 ($disks | each {|d| [$d (disk-model $d)] } | flatten)
    } else {
        ^lsblk -dpo NAME,SIZE,MODEL ...$disks
        input (text-fill $e.plain {choices: $disks})
    }

    if (path-kind $disk) == "" or not (succeeds test -b $disk) { die (text-fill $e.invalid {value: $disk}) }
    if (^lsblk -dno TYPE $disk | complete | get stdout | str trim) != "disk" { die (text-fill $e.invalid_part {value: $disk}) }

    if (assume) and (env-or BOOTSTRAP_REINSTALL) != "1" {
        match (stage-in-progress $disk) {
            "running" => (die (text-fill $e.in_progress {disk: $disk}))
            "stopped" => (die (text-fill $e.in_progress_stopped {disk: $disk, resume: $STAGE_RESUME}))
        }
    }

    let layout = ^lsblk -o NAME,SIZE,MODEL,FSTYPE,LABEL $disk
    let erase = text-fill $e.confirm.text {disk: $disk}
    let typed = if (assume) { $disk } else if (tui) {
        screen $e.confirm.title inputbox $"($layout)\n\n($erase)"
    } else {
        print $layout
        input $"($erase) "
    }

    if $typed != $disk { die $m.aborted }
    {disk: $disk, disk_model: (disk-model $disk)}
}

def question-ask [q: record, e: record, c: record]: nothing -> record {
    assert ($e.kind in $QUESTION_KINDS) $"question-ask: ($e.id) has kind ($e.kind), questions-check let it through"
    let m = $q.messages
    let one = {|value| {} | insert $e.id $value }

    match $e.kind {
        "text" => (do $one (answer-text $m $e $c))
        "password" => (do $one (answer-password $m $e $c))
        "flag" => (do $one (answer-flag $m $e $c))
        "menu" => (do $one (answer-menu $e $c))
        "keymap" => (do $one (answer-keymap $m $e $c))
        "groups" => (do $one (answer-groups $e $c))
        "profile" => (answer-profile $e $c)
        "platform" => (answer-platform $e $c)
        "disk" => (answer-disk $m $e $c)
        _ => (error make {msg: $"($QUESTIONS): ($e.id) has kind ($e.kind), not one bootstrap.nu asks"})
    }
}

def step-home-network [q: record, c: record]: nothing -> record {
    let gateway = if $c.home_network { home-gateway-line } else { null }
    if $c.home_network and $gateway == null { log-warn $q.messages.no_router }
    $c | merge {home_gateway: $gateway, home_ssid: (if $c.home_network { home-ssid } else { "" })}
}

def step-platform-load [q: record, c: record]: nothing -> record {
    assert (not $c.server or $c.generic) "step-platform-load: a server counts as one named machine"
    assert ($c.platform | is-not-empty) "step-platform-load: runs before the platform is answered"
    let c = if not $c.generic {
        let file = $c.repo | path join platforms $"($c.platform).nuon"
        let p = open $file

        if ($p.hostname? | is-empty) { die $"($file) sets no hostname" }
        let all = platform-groups-all $c.repo
        let options = platform-options-read $c.repo $c.platform

        let secure_boot = if ($options | get --optional $SBCTL_MODULE | get --optional enable) == false { "off" } else if (
            $p.facts?.secure_boot_own_keys? | default false
        ) { "own" } else { "microsoft" }

        $c | merge {
            hostname: $p.hostname
            groups: ($p.groups? | default $all)
            form_factor: ($p.form_factor? | default "")
            homelab: ($p.facts?.homelab? | default false)
            secure_boot: $secure_boot
            options: $options
        }
    } else if $c.server {
        let template = $c.repo | path join platforms $"($SERVER).nuon"
        $c | merge {form_factor: $SERVER, groups: (open $template | get groups), options: (platform-options-read $c.repo $SERVER)}
    } else if $c.host_wsl { $c | merge {form_factor: "wsl"} } else { $c }

    let machine_wsl = $c.form_factor == "wsl"
    if $machine_wsl and not $c.host_wsl { die (text-fill $q.messages.wsl_machine $c) }
    $c | merge {machine_wsl: $machine_wsl}
}

# Whether the firmware is in Secure Boot Setup Mode, read before the secure boot question so it can default to off.
def step-firmware [c: record]: nothing -> record {
    $c | merge {setup_mode: ((try { open --raw $SETUP_MODE_VAR | into binary | last 1 | into int } catch { 0 }) == 1)}
}

def step-install-checks [q: record, c: record]: nothing -> record {
    let m = $q.messages
    if not (on-archiso) { die $m.not_iso }
    if not ("/sys/firmware/efi" | path exists) { die $m.not_uefi }
    if not (online) { die $m.offline }

    $c
}

# A /proc/meminfo field in KiB, 0 when absent.
export def meminfo-kib [text: string, field: string]: nothing -> int {
    assert ($field =~ '^\w+$') $"meminfo-kib: ($field) is no field name"
    $text | parse --regex ('(?m)^' + $field + ':\s+(?<kib>\d+) kB$') | get --optional 0.kib | default 0 | into int
}

export def luks-pbkdf-memory-kib [available_kib: int]: nothing -> int {
    [($available_kib // $LUKS_PBKDF_MEMORY_SHARE) $LUKS_PBKDF_MEMORY_MAX_KIB] | math min
}

# MemTotal against RAM_MIN_MIB less its reserve: the message naming both when short, else null.
export def ram-short [m: record, total_kib: int]: nothing -> any {
    let total_mib = $total_kib // 1024
    if $total_mib >= ($RAM_MIN_MIB * (100 - $RAM_RESERVED_PERCENT) // 100) { return null }
    text-fill $m.ram_low {ram: $total_mib, min: $RAM_MIN_MIB}
}

def step-run [q: record, step: string, c: record]: nothing -> record {
    match $step {
        "home-network" => (step-home-network $q $c)
        "firmware" => (step-firmware $c)
        "platform-load" => (step-platform-load $q $c)
        "install-checks" => (step-install-checks $q $c)
        _ => (error make {msg: $"($QUESTIONS): no step ($step) in bootstrap.nu"})
    }
}

# After an Esc or Cancel in a dialog: back to the previous question, this one again, or quit.
def question-stop [m: record, back: bool]: nothing -> string {
    let s = $m.stopped
    let items = (if $back { [back $s.back] } else { [] }) ++ [again $s.again quit $s.quit]
    try { dlg --title $s.title --no-tags --default-item ($items | first) --menu $s.text "0" (tui-width) "0" ...$items } catch { "quit" }
}

# Asks each question in order, running the steps between; an Esc offers back (answers kept), again or quit.
export def questions-walk [q: record, c: record]: nothing -> record {
    let m = $q.messages
    mut walk = $q
    mut c = $c
    mut index = 0
    # each question asked so far: its index and the answers before it
    mut asked = []

    while $index < ($walk.questions | length) {
        let e = $walk.questions | get $index
        if not (when-holds $e.when? $c) { $index += 1; continue }

        if $e.step? != null {
            $c = step-run $walk $e.step $c
            $index += 1
            continue
        }

        let answer = try { question-ask $walk $e $c } catch {|err| if $err.msg != $m.aborted or not (tui) or (assume) { error make $err }; null }

        if $answer != null {
        let undeclared = $answer | columns | where $it not-in $c
        assert ($undeclared | is-empty) $"questions-walk: an answer sets ($undeclared | str join ' '), which nothing declares"
            $asked = $asked | append {index: $index, c: $c}
            $c = $c | merge $answer
            $index += 1
            continue
        }

        match (question-stop $m ($asked | is-not-empty)) {
            "back" => {
                let last = $asked | last
                let answered = $asked.index | each {|i| $q.questions | get $i | get id } | uniq
                assert ($last.index < $index) $"questions-walk: back from ($index) goes to ($last.index)"
                $walk = questions-with-current $walk ($c | select ...$answered)
                $asked = $asked | drop 1
                $index = $last.index
                $c = $last.c
            }
            "again" => {}
            _ => (die $m.aborted)
        }
    }

    $c
}

def question-defaults [q: record]: nothing -> record {
    $q.questions | where {|e| $e.id? != null and $e.default? != null and not ($e.default | describe | str starts-with "record") }
    | each {|e| [$e.id $e.default] } | into record
}

# For the review re-walk: each id'd question's current answer becomes its default; profile and platform by name.
export def questions-with-current [q: record, c: record]: nothing -> record {
    let qs = $q.questions | each {|e|
        let current = if $e.id? == null { null } else { $c | get --optional $e.id }
        if $current != null { $e | upsert default $current | reject --optional default_when } else { $e }
    }

    let ids = {|questions| $questions | each { get --optional id } }
    assert equal (do $ids $qs) (do $ids $q.questions) "questions-with-current: the order of the questions changed"
    $q | upsert questions $qs
}

def summary-render [q: record, c: record]: nothing -> string {
    assert ("disk" in $q.summary.rows) "summary-render: the review has no row for the disk it erases"
    assert ($c.disk | is-not-empty) "summary-render: a review that names no disk to erase"
    let s = $q.summary
    let width = ($s.rows | values | each { str length } | math max) + 1

    $s.rows | items {|row, label|
        let value = match $row {
            "login" => $c.username
            "profile" => $"($c.profile) \((if ($c.capabilities | is-empty) { $s.profile_none } else { $c.capabilities | str join ' ' })\)"
            "machine" => $c.platform
            "hostname" => $c.hostname
            "keyboard" => $c.keymap
            "timezone" => $c.timezone
            "locale" => $c.locale
            "groups" => ($c.groups | str join " ")
            "home_network" => (if $c.home_gateway == null and ($c.home_ssid | is-empty) { $s.home_none } else {
                let wifi = if ($c.home_ssid | is-empty) { "" } else { text-fill $s.home_wifi {ssid: $c.home_ssid} }
                $"(text-fill $s.home_router {router: ($c.home_gateway | default $s.home_router_none)})($wifi)"
            })
            "disk" => (text-fill $s.disk {disk: $c.disk, model: $c.disk_model, encryption: (if $c.encrypt { $s.encrypted } else { $s.unencrypted })})
            "secure_boot" => (if $c.secure_boot == "off" { $s.secure_boot_off } else if $c.setup_mode { $c.secure_boot } else {
                text-fill $s.secure_boot_no_setup_mode $c
            })
            "root" => (if ($c.root_password | is-empty) { $s.root_locked } else { $s.root_set })
            "ssh_key" => (if ($c.ssh_key | is-not-empty) { $c.ssh_key | split row " " | first } else if $c.server { $s.ssh_key_none } else { null })
            _ => (error make {msg: $"($QUESTIONS): summary row ($row), not one bootstrap.nu fills"})
        }

        if $value == null { null } else { $"($label | fill --width $width)($value)" }
    } | compact | str join "\n"
}

def wsl-install [q: record, c: record]: nothing -> nothing {
    assert $c.host_wsl $"wsl-install: ($c.platform) is a WSL machine, this host is none"
    assert ($c.disk | is-empty) $"wsl-install: a disk answer, ($c.disk), where nothing is erased"
    if ($c.user_password | is-empty) { die $q.messages.wsl_password_empty }
    if (tui) { ^clear }
    user-setup ($c | merge {target_root: ""})
    $"($c.hostname)\n" | save --force /etc/hostname
    open --raw ($c.repo | path join scripts lib bootstrap wsl.conf)
        | str replace --all "@USER@" $c.username | str replace --all "@HOSTNAME@" $c.hostname | save --force /etc/wsl.conf
    log-info $q.messages.wsl_done
}

# The questions as bootstrap.nu can ask them, checked before the first one is put.
export def questions-check [q: record]: nothing -> nothing {
    let asked = $q.questions | where {|e| $e.id? != null }
    let steps = $q.questions | where {|e| $e.step? != null } | get step
    let envs = $asked | select id env | uniq
    let kinds = $asked | get kind | uniq
    let menus = $asked | where {|e| $e.kind in [keymap menu platform profile] }
    let off_menu = $menus | where {|e| $e.default not-in $e.options.value } | get id
    let unmatched = $asked | where {|e| $e.pattern? != null and ($e.default? | default "" | describe) == string }
        | where {|e| ($e.default? | default "") != "" and $e.default !~ $e.pattern } | get id
    let secure_boot = $asked | where id == secure_boot | each { get options.value } | flatten | uniq | sort
    let ids = $q.questions | each {|e| $e.id? | default $e.step? }
    let place = {|id| $ids | enumerate | where item == $id | get 0.index }
    let later = $q.questions | enumerate | each {|e|
        let known = ($ids | first $e.index) ++ $QUESTION_FACTS
        $e.item.when? | default {} | columns | where $it not-in $known
    } | flatten
    let per_platform = $asked | where {|e| $e.default? | describe | str starts-with "record" }
    let shifted = $asked | where {|e| $e.default_when? | default [] | any {|d| $d.value not-in $e.options.value } } | get id

    assert equal (($asked | length) + ($steps | length)) ($q.questions | length) (
        "questions-check: an entry is neither a question nor a step, or both")
    assert ($kinds | all {|k| $k in $QUESTION_KINDS }) $"questions-check: a kind of ($kinds | str join ' ') nothing asks"
    assert ($steps | all {|s| $s in $QUESTION_STEPS }) $"questions-check: a step of ($steps | str join ' ') nothing runs"
    assert equal ($envs.id | uniq) $envs.id $"questions-check: one answer reads two variables: ($envs | to nuon)"
    assert equal ($envs.env | uniq) $envs.env $"questions-check: one variable answers two questions: ($envs | to nuon)"
    assert ($q.answers.id | all {|id| $id not-in $envs.id }) "questions-check: an answer-file key is a question's too, the answer file reads one"
    assert ($envs.env | all { str starts-with "BOOTSTRAP_" }) $"questions-check: a variable of ($envs.env | str join ' ') is not BOOTSTRAP_*"
    assert ($off_menu | is-empty) $"questions-check: the default of ($off_menu | str join ' ') is no option"
    assert ($unmatched | is-empty) $"questions-check: the default of ($unmatched | str join ' ') fails its own pattern"
    assert equal $secure_boot $SECURE_BOOT_MODES "questions-check: secure boot offers other modes than user-setup writes"
    assert ($shifted | is-empty) $"questions-check: a default_when of ($shifted | str join ' ') is no option"
    assert ($later | is-empty) $"questions-check: a when names ($later | str join ' '), not answered by then"
    assert ($per_platform | all {|e| ($e.default | columns | sort) == ($e.when.platform | sort) }) (
        "questions-check: a default lacks a platform it is asked for")
    assert ($asked | where kind == text | all {|e| $e.pattern? != null or $e.id == locale }) "questions-check: a text answer nothing validates"
    assert ($asked | where kind == password | all {|e| $e.default? == null }) "questions-check: a password with a default"
    assert ($asked | all {|e| $e.invalid? == null or ($e.invalid | str contains "{value}") }) "questions-check: a refusal does not name the value"
    assert ((do $place platform) < (do $place platform-load)) "questions-check: platform-load runs before the platform is known"
    assert ((do $place firmware) < (do $place secure_boot)) "questions-check: secure boot is asked before the firmware is read"
    assert ((do $place install-checks) < (do $place disk)) "questions-check: a disk is asked for before the machine can take one"
}

# What the constants above must agree on, checked before the first effect: past it a stop leaves an erased disk.
# What the constants above must agree on, checked before the first effect: past it a stop leaves an erased disk.
export def layout-check []: nothing -> nothing {
    let place = {|hook| $HOOKS | enumerate | where item == $hook | get 0.index }
    let unlock = do $place sd-encrypt
    let part_types = [$PART_TYPE_ESP $PART_TYPE_LUKS $PART_TYPE_ROOT]
    let dropins = [$HOSTNAME_DROPIN $LUKS_CRYPTO_DROPIN $STAGE_MKINITCPIO_DROPIN]
    let probe_url = $HOMELAB_MIRROR_PROBE

    assert equal $SUBVOLS.0.mount "/" "layout-check: the root subvolume mounts first, the others go inside it"
    assert equal $SUBVOLS.0.name "@" "layout-check: the cmdline's rootflags name @"
    assert equal ($SUBVOLS.name | uniq) $SUBVOLS.name "layout-check: two subvolumes share a name"
    assert equal ($SUBVOLS.mount | uniq) $SUBVOLS.mount "layout-check: two subvolumes share a mount point"
    assert ($SUBVOLS.mount | all { str starts-with "/" }) "layout-check: a subvolume's mount point is not absolute"
    assert equal ($part_types | uniq) $part_types "layout-check: two partition types are the same"
    assert ($LUKS_SECTOR_SIZE in [512 4096]) $"layout-check: LUKS2 takes no ($LUKS_SECTOR_SIZE) byte sectors here"
    assert equal ($HOOKS | uniq) $HOOKS "layout-check: an initramfs hook runs twice"
    assert ((do $place systemd) < $unlock) "layout-check: sd-encrypt needs the systemd hook before it"
    assert ((do $place keyboard) < $unlock) "layout-check: no keyboard at the disk password prompt"
    assert ((do $place sd-vconsole) < $unlock) "layout-check: the disk password prompt would have the us keymap"
    assert ((do $place block) < $unlock) "layout-check: sd-encrypt runs before the disk is there"
    assert ((do $place autodetect) < (do $place block)) "layout-check: autodetect trims only the hooks after it"
    assert ($unlock < (do $place filesystems)) "layout-check: the root filesystem comes before its unlock"
    assert equal ($dropins | uniq) $dropins "layout-check: two mkinitcpio drop-ins overwrite each other"
    assert ($dropins | all { $in =~ '^/etc/mkinitcpio\.conf\.d/[^/]+\.conf$' }) $"layout-check: mkinitcpio skips one of ($dropins | str join ' ')"
    assert equal ($PACSTRAP | uniq) $PACSTRAP "layout-check: pacstrap names a package twice"
    assert ("nushell" in $PACSTRAP) "layout-check: the first boot's unit runs nu"
    assert ("networkmanager" in $PACSTRAP) "layout-check: target-system enables NetworkManager"
    assert ("sudo" in $PACSTRAP) "layout-check: user-setup checks its drop-in with visudo"
    assert ("cryptsetup" in $PACSTRAP) "layout-check: sd-encrypt's hook copies cryptsetup into the initramfs"
    assert ("btrfs-progs" in $PACSTRAP) "layout-check: the root filesystem is btrfs"
    assert equal ($SECRETS_TOOLS | uniq) $SECRETS_TOOLS "layout-check: a secrets tool is named twice"
    assert equal $HOOKS.0 base "layout-check: base lays out the initramfs the other hooks fill"
    assert ($MOUNT != "/") "layout-check: the install would mount over the running system and unmount it"
    assert equal $STAGE_KEY_FILE $"/etc/cryptsetup-keys.d/($LUKS_NAME).key" "layout-check: systemd finds a volume's key by its name"
    assert ($STAGE_KEY_BYTES >= 32) $"layout-check: a stage key of ($STAGE_KEY_BYTES) bytes is weaker than the disk's cipher"
    assert ($LUKS_PBKDF_MEMORY_SHARE > 1) "layout-check: argon2id would take all the memory left"
    assert ($RAM_RESERVED_PERCENT < 100) "layout-check: a machine without memory passes"
    assert ($TUI_WIDTH_MIN < $TUI_WIDTH) "layout-check: the narrowest dialog is wider than the widest"
    assert ($TUI_TEXT_MARGIN < $TUI_WIDTH_MIN) "layout-check: a dialog has no room for its text"
    assert not ($probe_url | str contains "$") $"layout-check: ($probe_url) keeps a placeholder"
    assert ($LOGIN_SHELL | path basename | $in in $PACSTRAP) $"layout-check: ($LOGIN_SHELL) is not installed"
    assert not ($CMDLINE_TAIL | str contains "root") "layout-check: the tail names a root, target-system writes it"
    assert not ($STAGE_SUDOERS_DROPIN | path basename | str contains ".") $"layout-check: sudo skips ($STAGE_SUDOERS_DROPIN)"
    assert (($STAGE_SUDOERS_DROPIN | path basename) > "10-wheel") "layout-check: sudo's last match wins, the wheel rule would ask for a password"
    assert equal ($STAGE_ESP_MARKER | path dirname) /boot "layout-check: stage-in-progress looks for the marker at the ESP's root"
    assert not ($STAGE_ESP_RUNNING | str starts-with $STAGE_ESP_STOPPED) "layout-check: a running chain's marker reads as stopped"
    assert equal ($STAGE_UNIT | path basename) dotfiles-stage.service "layout-check: stage-arm enables dotfiles-stage.service"
    assert equal ($STAGE_LUKS_DEVICE | path dirname) ($STAGE_NEXT | path dirname) (
        "layout-check: stage-arm makes only the dir of STAGE_NEXT")
    assert equal ($STAGE_REPORT | path dirname) ($STAGE_NEXT | path dirname) "layout-check: the report's url goes into a dir nothing made"
    assert equal ($HOME_GATEWAYS | uniq) $HOME_GATEWAYS "layout-check: the home gateway goes twice into one file"
}

# The answers as the install relies on them, the last stop before the disk: every refusal of mine came earlier.
export def answers-check [c: record]: nothing -> nothing {
    let custom = $c.profile == $PROFILE_CUSTOM
    let generic = $c.platform in [$PLATFORM_NEW $SERVER]

    assert not $c.machine_wsl $"answers-check: ($c.platform) is a WSL machine, which has no disk to erase"
    assert not $c.host_wsl "answers-check: inside WSL, which has no disk to erase"
    assert equal $c.target_root $MOUNT "answers-check: the install writes somewhere else than it mounts"
    assert ($c.disk | is-not-empty) "answers-check: no disk"
    assert ($c.username | is-not-empty) "answers-check: no login name"
    assert ($c.user_password | is-not-empty) $"answers-check: ($c.username) has no password"
    assert (not $c.encrypt or ($c.password | is-not-empty)) "answers-check: the disk would be encrypted with an empty password"
    assert ($c.password !~ '[\r\n]') "answers-check: the disk password holds a line end, which the boot prompt cannot type"
    assert ($c.user_password !~ '[\r\n]') "answers-check: the login password holds a line end, chpasswd would read a second entry"
    assert ($c.root_password !~ '[\r\n]') "answers-check: the root password holds a line end, chpasswd would read a second entry"
    assert ($c.hostname | is-not-empty) "answers-check: no hostname"
    assert ($c.hostname =~ '^[A-Za-z0-9-]+$') $"answers-check: the hostname ($c.hostname) breaks /etc/hosts"
    assert ($c.ssh_key !~ '[\r\n]') "answers-check: the ssh key is more than one line of authorized_keys"
    assert ($c.keymap | is-not-empty) "answers-check: no keymap, the disk password prompt would have the us one"
    assert ($c.locale | is-not-empty) "answers-check: no locale"
    assert ($c.timezone | is-not-empty) "answers-check: no timezone, /etc/localtime would point at a dir"
    assert ($c.groups | is-not-empty) "answers-check: no groups, the first apply would do nothing"
    assert ("base" in $c.groups) "answers-check: without base the first apply configures no boot"
    assert ($c.secure_boot in $SECURE_BOOT_MODES) $"answers-check: secure boot is ($c.secure_boot)"
    assert equal $c.generic $generic $"answers-check: ($c.platform) counts as generic: ($c.generic)"
    assert (not $c.server or $c.generic) $"answers-check: a server on the named machine ($c.platform)"
    assert (not $c.homelab or not $c.generic) $"answers-check: ($c.platform) is no named machine, yet a homelab one"
    assert ($c.form_factor != "wsl") "answers-check: a WSL form factor outside WSL"
    assert ($c.home_gateway == null or $c.home_network) "answers-check: a home gateway without the home network"
    assert equal ($c.profile_file | is-empty) $custom $"answers-check: the profile ($c.profile) with the file '($c.profile_file)'"
    assert (not $custom or ($c.capabilities | is-empty)) $"answers-check: no profile, yet the capabilities ($c.capabilities | str join ' ')"
    assert (not ($c.home_ssid | is-not-empty) or $c.home_network) $"answers-check: the home wifi ($c.home_ssid) without the home network"
    assert ((zram-config-render $c) !~ '@[A-Z_]+@') "answers-check: zram-generator.conf keeps a placeholder"
}

# Asks or reads every answer, then partitions, installs and arms the stage chain (or sets up WSL); root only.
export def bootstrap-run [repo: path, platform_arg: string]: nothing -> nothing {
    let q = open $QUESTIONS
    let m = $q.messages

    if not (is-admin) { die $m.root }
    if not (on-archiso) and not (on-wsl) { die $m.host }
    questions-check $q
    layout-check
    $env.LOG_TAG = "bootstrap"
    let wsl = on-wsl
    let ram = if $wsl { null } else { ram-short $m (meminfo-kib (open --raw $MEMINFO) MemTotal) }

    if $ram != null { die $ram }
    mirrors-rank
    tui-init
    if (tui) { screen $m.welcome.title msgbox (if $wsl { $m.welcome.text_wsl } else { $m.welcome.text }) | ignore }

    let start = {
        repo: $repo platform_arg: $platform_arg host_wsl: $wsl machine_wsl: false platforms: (platform-names $repo)
        password_given: (env-or BOOTSTRAP_PASSWORD | is-not-empty) username: "" profile: $PROFILE_CUSTOM profile_file: ""
        capabilities: [] platform: "" generic: false server: false hostname: "" groups: [] form_factor: "" homelab: false
        home_network: false home_gateway: null home_ssid: "" target_root: $MOUNT password: ""
        user_password: (env-or BOOTSTRAP_USER_PASSWORD) root_password: (env-or BOOTSTRAP_ROOT_PASSWORD) options: {}
        ssh_key: "" disk: "" disk_model: "" setup_mode: false
    }

    mut c = questions-walk $q ($start | merge (question-defaults $q))
    # the stub's keymap seeds only the first walk; then the chosen keymap is the default, so drop the seed
    hide-env --ignore-errors BOOTSTRAP_KEYMAP_DEFAULT

    if $c.machine_wsl {
        wsl-install $q $c
        return
    }

    # review gate: nothing is written before this; a change re-walks with the current answers prefilled
    if (tui) and not (assume) {
        loop {
            let summary = summary-render $q $c
            let text = $"($summary)\n\n(text-fill $q.summary.question $c)"
            let items = [install $q.summary.install review $q.summary.review quit $q.summary.quit]

            # clamped box height (not auto "0") so a long summary on a short console scrolls instead of aborting
            let rows = height $text ($TUI_BOX_ROWS + ($items | length) // 2)

            let choice = try {
                dlg --title $q.summary.title --no-tags --default-item install --menu $text $rows (tui-width) "0" ...$items
            } catch {|err|
                if $err.msg != $m.aborted { error make $err }
                question-stop $m false
            }

            if $choice == "again" { continue }
            if $choice == "quit" { die $m.aborted }
            if $choice == "install" { ^clear; break }
            # re-walk from a fresh base so a changed platform re-derives its facts; current answers prefill
            $c = questions-walk (questions-with-current $q $c) ($start | merge (question-defaults $q))
        }
    } else {
        let summary = summary-render $q $c
        print $summary
        if not (assume) and not (yes $q.summary.title (text-fill $q.summary.question $c)) { die $m.aborted }
    }

    $env.BOOTSTRAP_TUI = "0"

    # derived after the review loop, so a changed encryption or password choice is reflected
    let password = one-line (env-or BOOTSTRAP_PASSWORD) "password"
    let luks = if $c.encrypt { $c.password } else { "" }

    if ($c.user_password | is-empty) { $c.user_password = if $c.encrypt { $luks } else { $password } }
    if ($c.user_password | is-empty) { die (text-fill $m.password_missing $c) }
    # refused here: user-setup's own check runs on an erased disk
    one-line $c.user_password "user password" | ignore
    one-line $c.root_password "root password" | ignore

    # a closure captures no mut
    let c = $c
    let disk = $c.disk
    answers-check $c

    # a homelab machine's install needs [lsck0]: with the lab down it dies here, before the disk is touched
    if $c.homelab and ($PACMAN_CONF | path exists) { pacman-conf-lsck0 (open --raw $PACMAN_CONF) true {|| lsck0-reachable } | ignore }

    let parts = span partition {} {
        ^umount -R $MOUNT | complete | ignore
        ^cryptsetup close $LUKS_NAME | complete | ignore
        disk-release $disk
        let held = ^lsblk -lno MOUNTPOINTS $disk | lines | each { str trim } | where $it != ""
        if ($held | is-not-empty) { die $"($disk) is in use, mounted at ($held | str join ' ')" }
        ^lsblk -J -lnpo NAME,TYPE $disk | from json | get blockdevices | where type == part | each { ^wipefs -af $in.name } | ignore
        ^wipefs -af $disk
        ^sgdisk --zap-all $disk
        ^sgdisk -n $"1:0:+($ESP_SIZE_MIB)M" -t $"1:($PART_TYPE_ESP)" -c 1:ESP $disk
        let per_4k = $LUKS_SECTOR_SIZE // (^blockdev --getss $disk | into int)
        let first = ^sgdisk -F $disk | into int
        let last = ^sgdisk -E $disk | into int
        let kind = if $c.encrypt { {type: $PART_TYPE_LUKS, name: cryptroot} } else { {type: $PART_TYPE_ROOT, name: root} }

        ^sgdisk -n $"2:($first):($first + ($last - $first + 1) // $per_4k * $per_4k - 1)" -t $"2:($kind.type)" -c $"2:($kind.name)" $disk
        ^partprobe $disk
        ^udevadm settle
        let parts = ^lsblk -J -lnpo NAME,TYPE $disk | from json | get blockdevices | where type == part | get name
        if ($parts | length) != 2 { die $"expected 2 partitions on ($disk) after partitioning, got ($parts | length)" }

        if $c.encrypt {
            let memory = luks-pbkdf-memory-kib (meminfo-kib (open --raw $MEMINFO) MemAvailable)
            $luks | ^cryptsetup --batch-mode luksFormat ...$LUKS_FORMAT --pbkdf-memory $memory --key-file - $parts.1
            $luks | ^cryptsetup open ...$LUKS_OPEN --key-file - $parts.1 $LUKS_NAME
        }

        let root = if $c.encrypt { $"/dev/mapper/($LUKS_NAME)" } else { $parts.1 }
        ^mkfs.fat -F 32 -n ESP $parts.0
        ^mkfs.btrfs -f -L arch $root
        ^mount $root $MOUNT
        for s in $SUBVOLS { ^btrfs subvolume create ($MOUNT | path join $s.name) }
        ^umount $MOUNT

        for s in $SUBVOLS {
            let at = $"($MOUNT)($s.mount)" | str trim --right --char "/"
            mkdir $at
            ^mount -o $"($BTRFS_OPTS),subvol=($s.name)" $root $at
        }

        mkdir $"($MOUNT)/boot"
        ^mount -o umask=0077 $parts.0 $"($MOUNT)/boot"
        let uuid = if $c.encrypt { ^cryptsetup luksUUID $parts.1 } else { ^blkid -p -s UUID -o value $parts.1 } | str trim
        {esp: $parts.0, root: $parts.1, uuid: $uuid}
    }

    span pacstrap {} {
        wait-until $SYNC_WAIT 1sec {
            let synced = (^timedatectl show -p NTPSynchronized --value | str trim) == "yes"
            $synced and (^systemctl show -p ActiveState --value archlinux-keyring-wkd-sync.service | complete | get stdout | str trim) != "activating"
        } | ignore

        let ucode = if (open --raw /proc/cpuinfo | str contains GenuineIntel) { "intel-ucode" } else { "amd-ucode" }
        let base = $HOMELAB_MIRROR | split row '$' | first

        if $c.homelab and not (open --raw $MIRRORLIST | str contains $base) and (
            succeeds curl -fs -m $MIRROR_PROBE_TIMEOUT_S -r 0-0 -o /dev/null $HOMELAB_MIRROR_PROBE
        ) {
            $"Server = ($HOMELAB_MIRROR)\n(open --raw $MIRRORLIST)" | save --force $MIRRORLIST
        }

        if ($PACMAN_CONF | path exists) {
            let conf = open --raw $PACMAN_CONF
            let synced = pacman-conf-lsck0 $conf $c.homelab {|| lsck0-reachable } | pacman-conf-parallel $in $c.repo
            if $synced != $conf { $synced | save --force $PACMAN_CONF }
        }

        # the disk is erased by now: a lost network must not end an unattended install here
        let pacstrapped = retry $PACSTRAP_TRIES $PACSTRAP_BACKOFF {
            try { ^pacman -Sy --noconfirm --needed archlinux-keyring; ^pacstrap -K $MOUNT ...$PACSTRAP $ucode; true } catch { false }
        }
        if not $pacstrapped { die $"pacstrap failed ($PACSTRAP_TRIES) times, pacman's own error is above" }
        if ($MIRROR_COUNTRIES | path exists) { ^install -Dm644 $MIRROR_COUNTRIES $"($MOUNT)($MIRROR_COUNTRIES)" }
        ^genfstab -U $MOUNT | save --append $"($MOUNT)/etc/fstab"

        if $c.encrypt {
            let key = $"($MOUNT)($STAGE_KEY_FILE)"
            mkdir ($key | path dirname)
            ^chmod 700 ($key | path dirname)
            ^head -c $STAGE_KEY_BYTES /dev/urandom | save --force --raw $key
            ^chmod 600 $key
            $luks | ^cryptsetup luksAddKey --key-file - --pbkdf pbkdf2 --pbkdf-force-iterations $STAGE_KEY_ITERATIONS $parts.root $key
            $"FILES+=\(($STAGE_KEY_FILE)\)\n" | save --force $"($MOUNT)($STAGE_MKINITCPIO_DROPIN)"
        }

        target-system $c $parts.uuid
    }

    wifi-carry $c
    # 600 as base/networkmanager writes them: the home gateway's mac is no other account's
    if $c.home_gateway != null {
        for f in $HOME_GATEWAYS { $"($c.home_gateway)\n" | save-atomic $"($MOUNT)($f)" --mode 600 }
    }

    if "secrets" in $c.capabilities {
        let installed = try { ^pacman -Sy --noconfirm --needed ...$SECRETS_TOOLS; true } catch { false }
        if not $installed { log-warn "secrets tools did not install, the config stage unlocks instead" }
        ^systemctl start pcscd.socket | complete | ignore

        let unlocked = try {
            with-env {DOTFILES: $repo, PROFILE_FILE: $c.profile_file} {
                ^nu --no-config-file ($repo | path join scripts dot.nu) secrets unlock
            }

            true
        } catch { false }

        if not $unlocked { log-warn "secrets stay locked for now" }
    }

    user-setup $c
    stage-arm $c $parts.uuid
    boot-next-installed $parts.esp
    let log = env-or LSCK0_LOG

    if ($log | is-not-empty) and ($log | path exists) {
        ^install -Dm600 $log $"($MOUNT)($ISO_LOG_TARGET)"
    }

    ^umount -R $MOUNT
    if $c.encrypt { ^cryptsetup close $LUKS_NAME }
    report-bootstrap-ok
    log-info (text-fill $m.done {delay: $REBOOT_DELAY})
    sleep $REBOOT_DELAY
    ^reboot
}
