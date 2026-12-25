use module.nu *
use std/assert

# virtual machines, plus distrobox containers and foreign-architecture binaries through qemu's static user mode
# (qemu-user-static-binfmt registers with the F flag: the interpreter opens at registration, so foreign ELFs run inside
# sandboxes and containers too)
export const meta = {
    packages: {
        pacman: [
            archiso distrobox dnsmasq gnome-boxes libvirt podman qemu-full qemu-user-static qemu-user-static-binfmt
            virt-install
        ]
    }
}

export const options = {
    nested: {type: bool, default: true, doc: "KVM guests may run their own guests", label: "Nested virtualization", apply: reboot}
}

const NESTED = {AuthenticAMD: kvm_amd, GenuineIntel: kvm_intel}
const DEFAULT_SUBNET = "192.168.122.0/24"
const DEFAULT_BRIDGE = "virbr0"
const SYSTEM_URI = "qemu:///system"

def --wrapped virsh-system [...args: string]: nothing -> any {
    assert ($args | is-not-empty) "virsh-system: bare virsh opens a shell and waits"
    assert ($args.0 !~ '^(-c|--connect)$') $"virsh-system: ($args) leaves ($SYSTEM_URI)"
    ^virsh -q -c $SYSTEM_URI ...$args
}

export def system [cfg: record] {
    if not (command-exists virsh) or $env.FORM_FACTOR? in [vm wsl] { return [] }
    let vendor = open /proc/cpuinfo | lines | parse --regex '^vendor_id\s*:\s*(?<v>\S+)' | get --optional 0.v
    let module = $NESTED | get --optional ($vendor | default "")

    assert ($NESTED | values | all { $in =~ '^kvm_\w+$' }) $"system: modprobe knows no module of ($NESTED | values)"
    let decls = [
        (unit-enable libvirtd.service --now)
        (step network)
        # no libvirt group: its polkit rule is a silent root for every member's process
        (polkit-rules config/49-libvirt.rules)
        (group-admins kvm)
        (if $cfg.nested and $module != null { file-text /etc/modprobe.d/kvm-nested.conf $"options ($module) nested=1\n" })
    ]

    let conf = $decls | compact | where target =~ '^/etc/modprobe\.d/'
    assert ($cfg.nested or ($conf | is-empty)) "system: nested is off and stays on"
    $decls
}

# Starts libvirt's NAT network unless its subnet is taken (a nested guest); slirp would give guest dns to portmaster.
export def network []: nothing -> nothing {
    assert ($DEFAULT_BRIDGE =~ '^virbr\d+$') $"network: libvirt's own route over ($DEFAULT_BRIDGE) would count as another's"
    assert ($DEFAULT_SUBNET =~ '^\d+(\.\d+){3}/\d+$') $"network: ip writes a route as a.b.c.d/n, ($DEFAULT_SUBNET) never matches"
    let taken = ^ip -j -4 route | from json | where dst == $DEFAULT_SUBNET and dev != $DEFAULT_BRIDGE | get --optional 0.dev

    if $taken != null {
        virsh-system net-autostart --disable default out> /dev/null
        log-note $"libvirt: ($DEFAULT_SUBNET) is already this machine's network on ($taken), the default network stays off"
        return
    }

    virsh-system net-autostart default out> /dev/null
    if (virsh-system net-info default | lines | any { $in =~ '^Active:.*yes' }) { return }
    virsh-system net-start default
}
