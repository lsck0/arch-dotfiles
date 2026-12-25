#!/usr/bin/env bash
# no-errexit: a failing probe is a finding to record, the rest must still be collected
set -uo pipefail
# the bundle gets shared: only its owner may read it
umask 077

usage() {
    echo "usage: collect-diagnostics [--root <mnt>] [dest]: logs, journals, network and dot state into" \
        "dest/diag-<host>-<time>/ (default: a mounted LSCK0 stick, else \$XDG_STATE_HOME/diagnostics; run from the stick, its own dir)"
    echo "  --root <mnt>: also read an installed system mounted at <mnt> (from the stick: open its LUKS root, mount @ there and @home, @log" \
        "as its fstab does): its journal, dot state, stage, install and sync logs, boot config"
}

# the installed system to read besides the running one, when this runs from the live iso
target=
while (($#)); do
    case $1 in
        -h | --help)
            usage
            exit 0
            ;;
        --root)
            [[ -n "${2:-}" && -d "$2" ]] || {
                usage >&2
                echo "collect-diagnostics: --root needs a mounted directory" >&2
                exit 2
            }
            target=$(realpath "$2")
            shift 2
            ;;
        *) break ;;
    esac
done

self=$(dirname "$(realpath "$0")")

# through sudo, dot state, checkout and session (bus, pipewire, Hyprland) are the invoking user's, not root's
as_user=()
user_home=$HOME
user_runtime=${XDG_RUNTIME_DIR:-/run/user/$UID}
if ((EUID == 0)) && [[ -n "${SUDO_USER:-}" ]]; then
    user_home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
    user_runtime=/run/user/$(id -u "$SUDO_USER")
    session=(XDG_RUNTIME_DIR="$user_runtime" DBUS_SESSION_BUS_ADDRESS="unix:path=$user_runtime/bus")
    hypr=$(find "$user_runtime/hypr" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %f\n' 2> /dev/null | sort -rn | head -n1 | cut -d' ' -f2)
    [[ -n $hypr ]] && session+=(HYPRLAND_INSTANCE_SIGNATURE="$hypr")
    wayland=$(find "$user_runtime" -maxdepth 1 -type s -name 'wayland-*' -printf '%f\n' 2> /dev/null | head -n1)
    [[ -n $wayland ]] && session+=(WAYLAND_DISPLAY="$wayland")
    as_user=(runuser -u "$SUDO_USER" -- env "${session[@]}")
fi

stick=$(findmnt -rno TARGET -S LABEL=LSCK0 2> /dev/null | head -n1)
if [[ -n "${1:-}" ]]; then
    dest=$1
elif [[ -n $stick ]]; then
    # the install stick's LSCK0 partition, beside the answer files' medium: the bundle travels with the stick
    dest=$stick
elif [[ -f "$self/dot.nu" ]]; then
    # never into the checkout (dot sync commits it) nor $HOME; made as the user: sudo leaves no root-owned parent
    dest=${XDG_STATE_HOME:-$user_home/.local/state}/diagnostics
    "${as_user[@]}" mkdir -p "$dest"
else
    dest=$self
fi
out="$dest/diag-$(cat /etc/hostname 2> /dev/null || uname -n)-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$out" || exit 1

if ((EUID == 0)); then
    as_root=()
elif sudo -n true 2> /dev/null || sudo -v; then
    as_root=(sudo -n)
else
    as_root=()
    echo "collect-diagnostics: no sudo, root-only commands are skipped" >&2
fi

# the bundle belongs to whoever ran it, through sudo the invoking user; FAT and NTFS (the stick) keep no owners
owner="$(id -u):$(id -g)"
((EUID == 0)) && owner=${SUDO_USER:+$SUDO_USER:}
case $(findmnt -rno FSTYPE -T "$out" 2> /dev/null) in
    vfat | exfat | msdos | ntfs | ntfs3 | fuseblk) owner= ;;
esac

run() {
    local file=$1
    shift
    {
        echo "\$ $*"
        if command -v "$1" > /dev/null 2>&1; then timeout 60 "$@" 2>&1; else echo "(not installed)"; fi
        echo
    } >> "$out/$file.txt"
}

root() {
    local file=$1
    shift
    if ((EUID == 0)) || ((${#as_root[@]})); then run "$file" "${as_root[@]}" "$@"; else echo "\$ $* (skipped, no root)" >> "$out/$file.txt"; fi
}

grab() {
    local f
    for f in "$@"; do [[ -r "$f" ]] && cp -RL "$f" "$out/files/" 2> /dev/null; done
}

# read as root into files/root/, apart from grab's: both layers keep e.g. a runs/ of their own
root_grab() {
    root_grab_into "$out/files/root" "$@"
}

root_grab_into() {
    local into=$1
    shift
    if ((EUID == 0)) || ((${#as_root[@]})); then
        "${as_root[@]}" cp -rL --no-preserve=mode,ownership "$@" "$into/" 2> /dev/null
        [[ -z $owner ]] || "${as_root[@]}" chown -R "$owner" "$out/files"
    fi
}

mkdir -p "$out/files/root"
# redacts cmdline passwords and psk, url userinfo, gateway macs, every mac in a wifi daemon's line (the bssids
# that locate the networks); no match crosses a quote, so json stays valid
redact=(-e 's/(lsck0\.[^[:space:]=]*(pass|psk|secret|token)[^[:space:]=]*=)(\\?"[^"]*"|[^[:space:]"\\]*)/\1<redacted>/gI'
    -e 's#(://)[^/@[:space:]"]+@#\1<redacted>@#g'
    -e 's/(lladdr )[^[:space:]"]+/\1<redacted>/g'
    -e '/NetworkManager|iwd|wpa_supplicant/ s/\b([0-9a-f]{2}:){5}[0-9a-f]{2}\b/<redacted>/gI')

echo "collecting into $out" >&2

run system date -Is
run system uname -a
run system cat /etc/os-release
run system hostnamectl
run system uptime
run system cat /proc/cmdline
run system timedatectl
run system localectl
run hardware lscpu
run hardware free -h
run hardware lspci -nnk
run hardware lsusb
run hardware lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,UUID,MOUNTPOINTS,TRAN,MODEL
run hardware findmnt
run hardware df -h
run hardware lsmod
run hardware cat /proc/swaps

run boot bootctl status
root boot sbctl status
root boot sbctl verify
run boot systemd-analyze
run boot systemd-analyze blame
run boot systemd-analyze critical-chain
root boot dmesg --level=err,warn
run boot journalctl --list-boots --no-pager

run units systemctl --failed --no-pager
run units "${as_user[@]}" systemctl --user --failed --no-pager
run units systemctl list-units --state=failed,activating,auto-restart --all --no-pager
run units systemctl list-jobs --no-pager
run units "${as_user[@]}" systemctl --user list-units --state=failed,activating,auto-restart --all --no-pager

run network ip -br link
run network ip addr
run network ip route
run network ip -6 route
run network ip rule
run network rfkill
run network nmcli general
run network nmcli radio
run network nmcli device
run network nmcli -f NAME,TYPE,DEVICE,AUTOCONNECT,ACTIVE connection
run network iw dev
run network resolvectl status
run network cat /etc/resolv.conf
run network systemctl status NetworkManager iwd wpa_supplicant systemd-resolved systemd-networkd --no-pager
run network ping -c 3 -W 2 1.1.1.1
run network ping -c 3 -W 2 archlinux.org
run network curl -sS -m 10 -o /dev/null -w '%{http_code} %{time_total}s %{speed_download}B/s\n' https://mirror.lsck0.dev/
root network nft list ruleset
root network iptables-save
root network ss -tunap
run network systemctl status sshd portmaster --no-pager

for dev in /sys/class/net/*; do
    link=${dev##*/}
    [[ $link == lo ]] && continue
    run links echo "== $link: $(cat "$dev/operstate" 2> /dev/null), mac $(cat "$dev/address" 2> /dev/null)"
    run links ethtool -P "$link"
    gateway=$(ip -4 route show default dev "$link" 2> /dev/null | awk '{print $3; exit}')
    [[ -n $gateway ]] && run links ip neigh show "$gateway" dev "$link"
    profile=$(nmcli -g GENERAL.CONNECTION device show "$link" 2> /dev/null)
    fields=connection.id,connection.type,802-11-wireless.ssid,802-11-wireless.cloned-mac-address,802-3-ethernet.cloned-mac-address
    fields+=,ipv4.method,ipv4.dns,ipv4.ignore-auto-dns,ipv6.method
    [[ -n $profile ]] && run links nmcli -f "$fields" connection show "$profile"
done
run links nmcli -f GENERAL.DEVICE,IP4.ADDRESS,IP4.GATEWAY,IP4.DNS,IP6.DNS device show
grab /run/home-network /etc/NetworkManager/homelab.env

# home-gateways is a secret (a gateway's mac is all a rogue access point needs): only its shape, one word per field
[[ -r /etc/NetworkManager/home-gateways ]] &&
    sed -E 's/[^[:space:]]+/<redacted>/g' /etc/NetworkManager/home-gateways > "$out/files/home-gateways"
root_grab /etc/NetworkManager/dispatcher.d

for name in archlinux.org example.com; do
    run dns getent ahosts "$name"
    run dns resolvectl query "$name"
done
run dns resolvectl statistics
run dns resolvectl dns

servers=$( (
    resolvectl dns 2> /dev/null | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}'
    nmcli -g IP4.DNS device show 2> /dev/null | tr '|' '\n'
    grep -oE '^nameserver +\S+' /etc/resolv.conf | awk '{print $2}'
    printf '%s\n' 1.1.1.1 9.9.9.9
) | grep -vE '^127\.|^$' | sort -u)

for server in $servers; do
    run dns dig +time=3 +tries=1 archlinux.org "@$server"
    run dns dig +time=3 +tries=1 +tcp archlinux.org "@$server"
    run dns dig +time=3 +tries=1 +tls archlinux.org "@$server"
done
run dns journalctl -b -u systemd-resolved -u portmaster --no-pager -n 300

run packages pacman -Qkq
run packages pacman -Qdtq
run packages cat /etc/pacman.conf
run packages cat /etc/pacman.d/mirrorlist
grab /var/log/pacman.log

run journal journalctl -b -p warning --no-pager
run journal_user "${as_user[@]}" journalctl --user -b -p warning --no-pager
run journal_net journalctl -b -u NetworkManager -u iwd -u wpa_supplicant -u nftables -u portmaster --no-pager
root journal_kernel journalctl -k -b --no-pager
root apparmor journalctl -k -b --no-pager -g 'apparmor="DENIED"'
root apparmor aa-status
run journal_full journalctl -b --no-pager -o short-monotonic
run journal_prev journalctl -b -1 --no-pager -o short-monotonic
run journal_user_full "${as_user[@]}" journalctl --user -b --no-pager -o short-monotonic
run coredumps coredumpctl list --no-pager

for unit in $(systemctl --failed --plain --no-legend 2> /dev/null | awk '{print $1}'); do
    run "failed_$unit" systemctl status "$unit" --no-pager -l
    run "failed_$unit" journalctl -b -u "$unit" --no-pager
done

for unit in $("${as_user[@]}" systemctl --user --failed --plain --no-legend 2> /dev/null | awk '{print $1}'); do
    run "failed_user_$unit" "${as_user[@]}" systemctl --user status "$unit" --no-pager -l
    run "failed_user_$unit" "${as_user[@]}" journalctl --user -b -u "$unit" --no-pager
done

if command -v zstd > /dev/null; then
    for boot in 0 -1 -2 -3 -4; do
        # json, not export: export prefixes a binary field with its length, which a redaction would falsify
        "${as_root[@]}" journalctl -b "$boot" -o json 2> /dev/null | sed -E "${redact[@]}" | zstd -q -T0 > "$out/journal-boot$boot.json.zst"
        [[ -s "$out/journal-boot$boot.json.zst" ]] || rm -f "$out/journal-boot$boot.json.zst"
    done
fi

grab /var/log/Xorg.0.log
root_grab /etc/NetworkManager/NetworkManager.conf /etc/NetworkManager/conf.d /etc/iwd/main.conf /etc/nftables.conf \
    /etc/systemd/network /etc/modprobe.d /etc/mkinitcpio.conf /etc/kernel/cmdline /etc/fstab /etc/crypttab

repo=$(dirname "$(dirname "$(realpath "$user_home/.local/bin/dot" 2> /dev/null)")" 2> /dev/null)
git_as=("${as_user[@]}")
[[ -f "$repo/scripts/dot.nu" ]] || {
    repo=/var/lib/dotfiles/repo
    git_as=()
}
# as the checkout's owner: git refuses a repo of another user (safe.directory), and root must not run a user's config
run dot "${git_as[@]}" git -C "$repo" log -3 --format='%h %ad %s'
run dot "${git_as[@]}" git -C "$repo" status --short

# by path: on PATH, dot can be graphviz's (root's secure_path lacks ~/.local/bin)
run dot "${as_user[@]}" "$repo/scripts/dot.nu" status
run dot "${as_user[@]}" "$repo/scripts/dot.nu" log
run dot "${as_user[@]}" "$repo/scripts/dot.nu" log --level WARN

grab "$repo"/FAILURES.* "$repo"/install.log "$repo"/config.log "$repo"/sync.log
grab "$user_home/.local/state/dotfiles/crash.json" "$user_home/.config/dotfiles/profile.nuon"
grab "$user_home/.local/state/dotfiles/runs" "$user_home/.local/state/dotfiles/ledger"
root dot cat /var/lib/dotfiles/crash.json
root dot ls -la /etc/sudoers.d
root_grab /var/lib/dotfiles-stage /var/lib/dotfiles/runs

# the installer's log: in the target once the bootstrap copied it, in /tmp on the live iso that ran it
root_grab /var/log/lsck0-install.log /tmp/lsck0-install.log /etc/issue.d

run session "${as_user[@]}" wpctl status
run session upower -d
run session sensors
run session loginctl list-sessions

# credentials from direnv or the shell: whole entries by name, multi-line values included
while IFS= read -r -d '' entry; do
    name=${entry%%=*}
    if [[ ${name^^} =~ TOKEN|KEY|SECRET|PASSWORD|PASS|CREDENTIAL|AUTH|COOKIE ]]; then
        printf '%s=<redacted>\n' "$name"
    else
        printf '%s\n' "$entry"
    fi
done < <(env -0) > "$out/session-env.txt"

run desktop "${as_user[@]}" hyprctl version
run desktop "${as_user[@]}" hyprctl monitors
run desktop "${as_user[@]}" journalctl --user -u quickshell -b --no-pager -o cat

newest() {
    local f best=
    for f in "$1"/*/"$2"; do [[ -e "$f" && (-z "$best" || "$f" -nt "$best") ]] && best=$f; done
    [[ -n "$best" ]] && grab "$best"
}

newest "$user_runtime/hypr" hyprland.log
newest "$user_runtime/quickshell/by-id" log.log

# the installed system under --root: what its last boots logged and what dot and the stage chain left there
if [[ -n $target ]]; then
    mkdir -p "$out/files/target"
    journal=$target/var/log/journal
    root target journalctl -D "$journal" --list-boots --no-pager

    for boot in 0 -1 -2; do
        root "target_journal_boot$boot" journalctl -D "$journal" -b "$boot" --no-pager -o short-monotonic
    done
    root target_journal_warn journalctl -D "$journal" -b 0 -p warning --no-pager
    root target cat "$target/etc/dotfiles/platform"
    root target ls -la "$target/var/lib/dotfiles-stage"

    root_grab_into "$out/files/target" "$target/var/lib/dotfiles-stage" "$target/var/lib/dotfiles/runs" \
        "$target/var/lib/dotfiles/crash.json" "$target/var/log/lsck0-install.log" "$target/var/log/pacman.log" \
        "$target/etc/mkinitcpio.conf" "$target/etc/kernel/cmdline" "$target/etc/fstab" "$target/etc/crypttab" \
        "$target/etc/vconsole.conf"

    # each login's checkout (FAILURES and the chain's logs at its root) and dot state; the dot link is absolute
    for home in "$target"/home/*; do
        [[ -d $home ]] || continue
        mkdir -p "$out/files/target/${home##*/}"
        link=$("${as_root[@]}" readlink "$home/.local/bin/dot" 2> /dev/null)
        checkout=
        [[ $link == /* ]] && checkout=$target$(dirname "$(dirname "$link")")

        root_grab_into "$out/files/target/${home##*/}" "$home/.local/state/dotfiles/runs" \
            "$home/.local/state/dotfiles/crash.json" "$home/.local/state/dotfiles/ledger" \
            ${checkout:+"$checkout"/FAILURES.* "$checkout"/install.log "$checkout"/config.log "$checkout"/sync.log}
    done
fi

grep -rlIZ -E 'lsck0\.|://|lladdr|NetworkManager|iwd|wpa_supplicant' "$out" | xargs -0r sed -i -E "${redact[@]}"
((EUID == 0)) && [[ -n $owner ]] && chown -R "$owner" "$out"
sync
echo "done: $out ($(du -sh "$out" | cut -f1))" >&2
