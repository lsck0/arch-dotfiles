use std/assert
use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]

# its system verb pins the host keys from keys/ssh-host/<host>/
export const meta = {
    packages: {pacman: [knockd openbsd-netcat openssh]}
    secrets: [
        "ssh-host/{host}/ssh_host_ed25519_key" "ssh-host/{host}/ssh_host_mldsa44_ed25519_key"
        "ssh-host/{host}/ssh_host_ecdsa_key" "ssh-host/{host}/ssh_host_rsa_key"
    ]
    native_only: [system]
    # wake-pc renders the initramfs unlock port from there
    inputs: [configs/base/boot/remote-unlock/services/tinysshd.conf]
    # sshd -t checks it before the rename; authorize keeps the lines outside its managed block
    writes: [/etc/ssh/sshd_config.d/10-hardening.conf ~/.ssh/authorized_keys]
}

const SSH_HOST_KEYS = $meta.secrets | path basename

export const options = {
    server: {
        type: bool
        default: true
        doc: ("Run sshd behind the port-knock, and base/endlessh's tarpit on 22; off keeps the client and ssh-agent "
            + "(wake-pc and offload need it on the target)")
        label: "SSH server"
    }
    port: {
        type: int
        default: 2222
        doc: "The port sshd listens on, reached through the port-knock (sshk, wake-pc, nftables)"
        label: "SSH port"
        min: 1
        max: 65535
    }
    knock: {
        type: list<int>
        default: [9003 7001 8002]
        doc: "The three ports knocked in order to open the sshd port to that address (sshk, wake-pc, nftables)"
        label: "Knock sequence"
    }
    homelab_hosts: {
        type: list<string>
        default: $HOMELAB.ssh_hosts
        doc: ("ssh patterns of the homelab's guests, router and hypervisor: root, accept-new host keys from "
            + "known_hosts.homelab (an owner's login on a homelab machine only); default the lab's zones, router and hypervisor")
        label: "Homelab ssh hosts"
    }
    wake_router: {
        type: string?
        default: $HOMELAB.router
        doc: ("The always-on homelab router whose `wol-pc` wakes the desktop (wake-pc, an owner's login on a homelab "
            + "machine only)")
    }
    wake_router_tunnel: {
        type: string?
        default: null
        doc: ("The router's address inside the wireguard tunnel, which wake-pc asks away from home: its lan address is "
            + "unrouted there, or shadowed by a foreign lan on the same subnet")
    }
    wake_host: {
        type: string?
        default: null
        doc: "The desktop wake-pc wakes and then ssh-es into"
    }
    wake_name: {
        type: string?
        default: null
        doc: ("wake_host's hostname, whose initramfs host key (configs/secrets/keys/initramfs-ssh) is pinned in "
            + "~/.ssh/known_hosts.initramfs; wake-pc sends the disk passphrase to no other")
    }
}

const DROPIN = "/etc/ssh/sshd_config.d/10-hardening.conf"
const MANAGED_BEGIN = "# arch-dotfiles managed keys (rebuilt from sources; edits outside this block are kept)"
const MANAGED_END = "# end arch-dotfiles managed keys"
const HOST_KEY_DIR = "/etc/ssh"
const PRIVATE_KEY = "configs/secrets/keys/ssh/private.asc"
const PUBLIC_KEY = "configs/secrets/keys/ssh/public.asc"
const UNLOCK_CONF = "../boot/remote-unlock/services/tinysshd.conf"
const ED25519_PK_BYTES = 32

export def system [cfg: record] {
    if not $cfg.server { return (unit-disable sshd.service --now) }
    assert ($cfg.port in $options.port.min..$options.port.max) $"ssh: no port ($cfg.port)"
    step sshd ($cfg.port | into string)
}

def host-keys-pin []: nothing -> bool {
    assert equal ($SSH_HOST_KEYS | uniq) $SSH_HOST_KEYS "host-keys-pin: two pinned keys land on one name"
    assert ($DROPIN | str starts-with $"($HOST_KEY_DIR)/") $"host-keys-pin: sshd reads its keys elsewhere than ($HOST_KEY_DIR)"
    # only with the secrets streamed unlocked: locked, a backup would land as plaintext over the git-crypt blobs
    let backup = if (system-secret ssh/public.asc | path exists) { host-file configs/secrets/keys/ssh-host }

    let pin = host-keys-install (host-file (system-secret ssh-host)) $HOST_KEY_DIR $backup
    if $pin.note != null { print $pin.note }

    $pin.rekeyed
}

# Copies the pinned host keys in dir over dest's where they differ; with none pinned the note names the backup command.
export def host-keys-install [dir: path, dest_dir: path, backup: any]: nothing -> record<rekeyed: bool, note: any> {
    let pinned = $SSH_HOST_KEYS | where {|k| ($dir | path join $k | path exists) }

    if ($pinned | is-empty) {
        let note = if $backup != null {
            ("note: ssh: no pinned host keys, a reinstall changes this host's identity; back them up from the "
                + $"checkout: mkdir -p ($backup) && sudo cp ($dest_dir)/ssh_host_*_key ($backup)/ "
                + $"&& sudo chown $USER: ($backup)/*")
        }

        return {rekeyed: false, note: $note}
    }

    assert ($dir != $dest_dir) $"host-keys-install: ($dir) installed onto itself"
    assert ($pinned | all { str starts-with ssh_host_ }) $"host-keys-install: none of sshd's: ($pinned | str join ' ')"
    # an unreadable key stops sshd's next start, which locks a remote login out
    let locked = $pinned | where {|k| not (secret-is-plaintext ($dir | path join $k)) }
    if ($locked | is-not-empty) { error make {msg: $"ssh: locked host keys, none installed: ($locked | str join ' ')"} }

    let rekeyed = $pinned | each {|k|
        let src = $dir | path join $k
        let dest = $dest_dir | path join $k

        if ($dest | path exists) and (open --raw $src) == (open --raw $dest) { return false }
        ^install -m600 $src $dest
        ^ssh-keygen -y -f $dest | ^install -m644 /dev/stdin $"($dest).pub"

        true
    } | collect | any { $in }

    {rekeyed: $rekeyed, note: null}
}

export def sshd [port: string]: nothing -> nothing {
    let rendered = open --raw config/10-hardening.conf | str replace --all "@PORT@" $port
    assert ($rendered =~ '(?m)^Port \d+$') $"ssh: 10-hardening.conf opens no port with ($port)"
    assert equal ($rendered | lines | where $it starts-with "Port " | length) 1 "ssh: sshd would listen on every Port line"
    # sshd keeps the first value it reads, so a line missing here is the distribution's default
    for line in ["PasswordAuthentication no" "KbdInteractiveAuthentication no" "PermitRootLogin no"] {
        assert ($line in ($rendered | lines)) $"ssh: 10-hardening.conf lacks ($line)"
    }

    let rekeyed = host-keys-pin

    # sshd -t needs host keys, absent before sshd's first start
    ^ssh-keygen -A

    let before = if ($DROPIN | path exists) { open --raw $DROPIN } else { null }

    if not (sshd-accepts $rendered) { error make {msg: "ssh: sshd rejects 10-hardening.conf, kept the previous config"} }

    if $rendered != $before {
        # staged beside the drop-in, so the rename that replaces it is atomic
        $rendered | ^install -Dm644 /dev/stdin $"($DROPIN).new"
        ^mv -f $"($DROPIN).new" $DROPIN
    }

    ^systemctl enable sshd.service
    let active = unit-active sshd.service

    # base/endlessh's tarpit holds 22 until its own verb runs after this one
    if $port == "22" { do { ^systemctl disable --now endlessh.service } | complete | ignore }
    if not $active or $rekeyed or $rendered != $before { ^systemctl reload-or-restart sshd.service }
}

# sshd -t on the live config with dropin in place of the installed drop-in, in a copy: nothing live changes
def sshd-accepts [dropin: string]: nothing -> bool {
    let conf_d = $DROPIN | path dirname
    assert ($DROPIN | str ends-with ".conf") $"sshd-accepts: sshd includes no ($DROPIN)"
    let live = open --raw /etc/ssh/sshd_config
    # without the include sshd never reads the drop-in, and -t would pass on a config that hardens nothing
    if $live !~ ('(?mi)^\s*Include\s+' + $conf_d + '/') { error make {msg: $"ssh: /etc/ssh/sshd_config includes no ($conf_d)"} }

    let result = tmp-dir-run {|dir|
        glob $"($conf_d)/*.conf" | where {|f| $f != $DROPIN } | each {|f| cp $f $dir } | ignore
        $dropin | save ($dir | path join ($DROPIN | path basename))
        $live | str replace --all $"($conf_d)/" $"($dir)/" | save ($dir | path join sshd_config)
        ^sshd -t -f ($dir | path join sshd_config) | complete
    }

    if $result.exit_code != 0 { print --stderr ($result.stderr | str trim) }

    $result.exit_code == 0
}

def ssh-dir [...file: string]: nothing -> path {
    assert ($file | all { $in !~ '^/' }) $"ssh-dir: ($file | str join ' ') would leave ~/.ssh"
    $nu.home-dir | path join .ssh ...$file
}

# The known_hosts line of an ed25519 host key given as tinyssh's bare 32 bytes.
export def known-hosts-ed25519 [address: string, port: string, public: binary]: nothing -> string {
    assert ($address !~ '[\s,*?]') $"known-hosts-ed25519: ($address | to nuon) is no single address"
    assert equal ($public | bytes length) $ED25519_PK_BYTES "known-hosts-ed25519: no bare ed25519 public key"
    # ssh's wire form: each field behind its length as 4 bytes, 11 for the type's name and 32 for the key
    let blob = [0x[0000000b] ("ssh-ed25519" | into binary) 0x[00000020] $public] | bytes collect | encode base64
    $"[($address)]:($port) ssh-ed25519 ($blob)\n"
}

# The initramfs tinysshd's port, read where it is set (offload reads it the same way).
def unlock-port []: nothing -> string {
    let port = open --raw $UNLOCK_CONF | parse --regex '(?m)^Environment=SSHD_PORT=(?<p>\d+)' | get --optional 0.p
    if $port == null { error make {msg: $"ssh: ($UNLOCK_CONF) sets no Environment=SSHD_PORT=, wake-pc needs its port"} }
    assert (($port | into int) in $options.port.min..$options.port.max) $"unlock-port: ($UNLOCK_CONF) sets no port: ($port)"
    $port
}

# known_hosts.initramfs: the pinned initramfs key of wake_name; locked secrets keep the live file.
def initramfs-hosts [cfg: record, dest: path]: nothing -> any {
    assert ($cfg.wake_name =~ '^[\w-]+$') $"initramfs-hosts: ($cfg.wake_name | to nuon) is no hostname, its key would be another path"
    assert ($dest | path basename | str starts-with known_hosts) $"initramfs-hosts: ssh reads no host keys from ($dest)"
    let key = secret-path keys initramfs-ssh $cfg.wake_name sshkeydir ed25519.pk
    if not ($key | path exists) { error make {msg: $"ssh: wake_name ($cfg.wake_name) has no pinned initramfs key ($key)"} }
    if not (secret-is-plaintext $key) { return (file-raw $dest null) }
    known-hosts-ed25519 $cfg.wake_host (unlock-port) (open --raw $key | into binary)
}

export def link [cfg: record] {
    let owner = profile-has secrets
    let homelab = $owner and (platform-has homelab)
    let bin = $nu.home-dir | path join .local bin
    let knock = $cfg.knock | str join " "

    assert ($cfg.homelab_hosts | all { $in !~ "\n" }) "ssh: a homelab host holds a line of ssh config"
    # sshk cannot open sshd's port without it
    if ($cfg.knock | is-empty) { error make {msg: "ssh: knock names no port"} }
    let hosts = if $homelab and ($cfg.homelab_hosts | is-not-empty) {
        [
            $"Host ($cfg.homelab_hosts | str join ' ')" "    User root"
            "    UserKnownHostsFile ~/.ssh/known_hosts.homelab" "    StrictHostKeyChecking accept-new" ""
        ] | str join "\n"
    } else { "" }
    let wakes = $homelab and $cfg.wake_router != null and $cfg.wake_host != null
    let initramfs_file = ssh-dir known_hosts.initramfs
    let initramfs = if $wakes and $cfg.wake_name != null { initramfs-hosts $cfg $initramfs_file }
    # its lines name the unlock port, so the booted sshd's key stays in known_hosts
    let wake_block = if $initramfs != null {
        $"Host ($cfg.wake_host)\n    UserKnownHostsFile ~/.ssh/known_hosts ~/.ssh/known_hosts.initramfs\n"
    } else { "" }

    [
        # claimed disabled: an orphan disable of the vendor unit would take ssh-agent.socket along (Also=)
        (unit-disable ssh-agent.service --now)
        (unit-enable ssh-agent.socket --now)
        (unit-file services/ssh-add.service --values {DOTFILES: $env.DOTFILES})
        (unit-switch ssh-add.service $owner)
        (file-text (ssh-dir config) $"Include ~/.ssh/config.d/*\n($hosts)($wake_block)" --mode 600)
        (if $initramfs != null { file-text $initramfs_file $initramfs --mode 600 })
        (if $owner and not (authorize-done) { step authorize })
        (file-render scripts/sshk.nu ($bin | path join sshk) {DOTFILES: $env.DOTFILES, PORT: $cfg.port, KNOCK: $knock}
            --mode 755)
        (if $wakes {
            let unlock = unlock-port
            # wake-pc would take the initramfs prompt for the booted machine's sshd
            assert ($unlock != ($cfg.port | into string)) $"ssh: the disk prompt and sshd both listen on ($unlock)"
            let values = {
                DOTFILES: $env.DOTFILES, ROUTER: $cfg.wake_router, ROUTER_TUNNEL: ($cfg.wake_router_tunnel | default "")
                HOST: $cfg.wake_host, PORT: $cfg.port, KNOCK: $knock
                UNLOCK_PORT: $unlock
            }
            file-render scripts/wake-pc.nu ($bin | path join wake-pc) $values --mode 755
        })
    ]
}

def mode-is [file: path, mode: string]: nothing -> bool {
    assert ($mode =~ '^([r-][w-][x-]){3}$') $"mode-is: ls never prints ($mode)"
    ($file | path exists) and (ls --long --directory $file | get 0.mode) == $mode
}

# The authorized_keys text authorize writes over the current one: the secrets' keys in the managed block.
def authorized-keys-render []: nothing -> string {
    let pubkey = $env.DOTFILES | path join $PUBLIC_KEY
    let keys = [$pubkey ...(glob ../yubikey/config/ssh-*.pub) (ssh-dir id_ed25519.pub)]
        | where { secret-is-plaintext $in } | each { open --raw $in | str trim } | where $it != "" | uniq

    assert ($MANAGED_BEGIN != $MANAGED_END) "authorized-keys-render: the managed block has one marker"
    assert ($keys | all { $in !~ 'PRIVATE KEY' }) "authorized-keys-render: a private key among the public ones"
    # the rebuilt block would drop every login the old one held
    if (secret-is-plaintext $pubkey) and ($keys | is-empty) { error make {msg: $"ssh: no key in ($pubkey), authorized_keys stays"} }

    let file = ssh-dir authorized_keys
    let raw = if ($file | path exists) { open --raw $file } else { "" }
    let existing = $raw | lines

    # a locked secrets store cannot read the committed key, so only append what is readable and never prune
    if not (secret-is-plaintext $pubkey) {
        let missing = $keys | where $it not-in $existing
        let base = if $raw == "" or ($raw | str ends-with "\n") { $raw } else { $raw + "\n" }

        return ($base + ($missing | to text))
    }

    # rebuild the managed block so a key rotated out of the sources loses access; lines outside it are kept
    let begin = $existing | enumerate | where item == $MANAGED_BEGIN | get --optional 0.index
    let end = $existing | enumerate | where item == $MANAGED_END | get --optional 0.index

    let kept = if $begin != null and $end != null and $end > $begin {
        ($existing | first $begin) ++ ($existing | skip ($end + 1))
    } else { $existing }

    let kept = $kept | where $it not-in $keys

    ($kept ++ [$MANAGED_BEGIN] ++ $keys ++ [$MANAGED_END]) | to text
}

def authorize-done []: nothing -> bool {
    let key = $env.DOTFILES | path join $PRIVATE_KEY
    let file = ssh-dir authorized_keys

    let modes = (not (secret-is-plaintext $key) or (mode-is $key rw-------)) and (mode-is (ssh-dir) rwx------)

    $modes and (mode-is $file rw-------) and (open --raw $file) == (authorized-keys-render)
}

# Installs the secrets' authorized_keys; git-crypt checks it out 0644, which ssh refuses.
export def authorize []: nothing -> nothing {
    # before the first change: it stops on a key that does not belong there
    let out = authorized-keys-render
    assert ($PRIVATE_KEY != $PUBLIC_KEY) "authorize: the private key is the one it authorizes"

    let key = $env.DOTFILES | path join $PRIVATE_KEY
    if (secret-is-plaintext $key) { ^chmod 600 $key }

    mkdir (ssh-dir)
    ^chmod 700 (ssh-dir)

    let file = ssh-dir authorized_keys
    if not ($file | path exists) { touch $file }
    ^chmod 600 $file

    if $out != (open --raw $file) { $out | save --force $file }
}
