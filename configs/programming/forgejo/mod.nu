use std/assert
use module.nu *

export const meta = {packages: {pacman: [tea]}}

export def link [cfg: record] {
    if not (profile-has secrets) { return [] }
    let secret = secret-path keys forgejo.env
    let inc = xdg config git forgejo.inc
    let ssh = $nu.home-dir | path join .ssh config.d forgejo
    let hosts = $nu.home-dir | path join .ssh known_hosts.forgejo
    let helper = $nu.home-dir | path join .local bin forgejo-credential
    # the forge's address for the tea wrappers in config/aliases.*
    let instance = xdg config forgejo tea.env
    # the token comes from the lab's share, so https git and tea work only where the lab is
    let lab = platform-has homelab
    let unlocked = secret-is-plaintext $secret
    let f = if $unlocked { env-file-load $secret }

    let texts = if $unlocked {
        let host = $f.FORGEJO_URL | url parse | get host
        let ssh_url = $f.FORGEJO_SSH | url parse
        let host_keys = open --raw config/known_hosts | lines
        (assert ($host_keys | all { $in =~ '^(ssh|ecdsa)-\S+ \S+$' })
            "forgejo: known_hosts holds more than a key type and a key, the address goes in front")
        assert equal $ssh_url.scheme ssh "forgejo: FORGEJO_SSH is no ssh address"
        assert ($f.FORGEJO_URL | str starts-with "https://") "forgejo: git would send the token unencrypted"

        {
            # proactiveAuth: the token goes with the first request, as Authelia redirects an anonymous one to its login
            inc: (if $lab {
                [$"[credential \"($f.FORGEJO_URL)\"]" "\thelper =" $"\thelper = ($helper)" $"\tusername = ($f.FORGEJO_USER)"
                    $"[http \"($f.FORGEJO_URL)\"]" "\tproactiveAuth = basic"] | to text
            } else { "" })
            ssh: ([$"Host ($host)" $"    HostName ($ssh_url.host)" $"    Port ($ssh_url.port)" "    User git"
                "    UserKnownHostsFile ~/.ssh/known_hosts.forgejo" "    StrictHostKeyChecking yes"] | to text)
            # the pinned host keys, for the address the secret names
            hosts: ($host_keys | each {|key| $"[($ssh_url.host)]:($ssh_url.port) ($key)" } | to text)
            instance: ([$"GITEA_INSTANCE_URL=($f.FORGEJO_URL)" $"GITEA_INSTANCE_SSH_HOST=($host)"] | to text)
        }
    } else {
        # locked secrets keep the live files instead of dropping them
        {inc: (file-raw $inc null), ssh: (file-raw $ssh null), hosts: (file-raw $hosts null), instance: (file-raw $instance null)}
    }

    if $texts.inc == null { return [] }

    [
        (if $lab { link-commands scripts/forgejo-credential.sh })
        # the tea wrappers read tea.env, so they go in only with it; until then tea is the plain binary
        (if $lab and $texts.instance != null { [(shell-aliases tea) (file-text $instance $texts.instance)] })
        (file-text $inc $texts.inc)
        (if $texts.ssh != null { file-text $ssh $texts.ssh --mode 600 })
        (if $texts.hosts != null { file-text $hosts $texts.hosts --mode 600 })
        # keyed by the key set and account: a new key or account registers again; away from the forge it waits
        (if $unlocked and $lab {
            let fingerprint = [$f.FORGEJO_URL $f.FORGEJO_USER ...(keys-local | sort)] | str join "\n" | hash sha256
            step keys-register --key $fingerprint --network
        })
    ]
}

# The owner's ssh public keys readable here.
def keys-local []: nothing -> list<string> {
    let keys = secret-path keys ssh public.asc
    | append (glob ($env.DOTFILES | path join configs base yubikey config ssh-*.pub))
    | append (glob ($nu.home-dir | path join .ssh *.pub))
    | where { secret-is-plaintext $in } | each { open --raw $in | str trim } | uniq
    assert ($keys | all { $in !~ 'PRIVATE KEY' }) "forgejo: a private key among the public ones, it would be sent to the forge"
    $keys
}

# Adds the owner's ssh public keys to the Forgejo account; away from the LAN and wireguard it exits pending.
export def keys-register []: nothing -> nothing {
    let secret = secret-path keys forgejo.env
    if not (secret-is-plaintext $secret) { return }
    let f = env-file-load $secret
    let api = $"($f.FORGEJO_URL)/api/v1/user/keys"
    let token = try { ^($nu.home-dir | path join .local bin forgejo-credential) token | str trim } catch { "" }
    if $token == "" { print "forgejo: the lab's token is not readable"; exit $EXIT_PENDING }
    let auth = [Authorization $"token ($token)"]
    assert ($api =~ '^https://[^/]+/api/') $"forgejo: the token would not go to the forge's api over tls: ($api)"

    let have = try { http get --max-time 10sec --headers $auth $api | get key | each { split row ' ' | get 1 } } catch {|e|
        print $"forgejo not reachable: ($e.msg)"
        exit $EXIT_PENDING
    }

    let added = keys-local | each {|key|
        let parts = $key | split row ' '
        if ($parts | length) < 2 or $parts.1 in $have { return true }
        let title = $parts | get --optional 2 | default $parts.0

        try {
            let body = {title: $"($title) (sys host | get hostname)", key: $key}
            http post --max-time 10sec --content-type application/json --headers $auth $api $body | ignore
            true
        } catch {|e| print $"note: forgejo: ssh key ($title) not added: ($e.msg)"; false }
    }

    if not ($added | all { $in }) { error make {msg: "forgejo: not every ssh key was added"} }
}
