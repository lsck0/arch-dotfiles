use module.nu *

export const meta = {packages: {pacman: [tea]}}

# locked secrets keep the live file instead of dropping it
def kept [target: path]: nothing -> any {
    if ($target | path exists) { open --raw $target } else { null }
}

export def link [cfg: record] {
    if not (profile-has secrets) { return [] }
    let secret = secret-path keys forgejo.env
    let store = xdg config git forgejo-credentials
    let inc = xdg config git forgejo.inc
    let tea = xdg config tea config.yml
    let ssh = $nu.home-dir | path join .ssh config.d forgejo
    let unlocked = secret-is-plaintext $secret
    let f = if $unlocked { env-file-load $secret }

    let texts = if $unlocked {
        let host = $f.FORGEJO_URL | url parse | get host
        let ssh_url = $f.FORGEJO_SSH | url parse

        {
            store: $"https://($f.FORGEJO_USER):($f.FORGEJO_TOKEN)@($host)\n"
            # proactiveAuth: the token goes with the first request, as Authelia redirects an anonymous one to its login
            inc: $"[credential \"($f.FORGEJO_URL)\"]\n\thelper =\n\thelper = store --file ($store)\n[http \"($f.FORGEJO_URL)\"]\n\tproactiveAuth = basic\n"
            tea: ({logins: [{name: lsck0, url: $f.FORGEJO_URL, token: $f.FORGEJO_TOKEN, default: true, ssh_host: $host, user: $f.FORGEJO_USER}]} | to yaml)
            ssh: ([$"Host ($host)" $"    HostName ($ssh_url.host)" $"    Port ($ssh_url.port)" "    User git"
                "    UserKnownHostsFile ~/.ssh/known_hosts.forgejo" "    StrictHostKeyChecking yes"] | to text)
        }
    } else {
        {store: (kept $store), inc: (kept $inc), tea: (kept $tea), ssh: (kept $ssh)}
    }

    if $texts.store == null { return [] }

    [
        ([[target text]; [$store $texts.store] [$tea $texts.tea] [$ssh $texts.ssh]] | where text != null
            | each {|t| file-text $t.target $t.text --mode 600 })
        (if $texts.inc != null { file-text $inc $texts.inc })
        (file-copy config/known_hosts ($nu.home-dir | path join .ssh known_hosts.forgejo) --mode 600)
        # keyed by the key set and account: a new key or account registers again; away from the forge it waits
        (if $unlocked {
            let fingerprint = [$f.FORGEJO_URL $f.FORGEJO_USER ...(keys-local | sort)] | str join "\n" | hash sha256
            step keys-register --key $fingerprint --network
        })
    ]
}

# The owner's ssh public keys readable here.
def keys-local []: nothing -> list<string> {
    secret-path keys ssh public.asc
    | append (glob ($env.DOTFILES | path join configs base yubikey config ssh-*.pub))
    | append (glob ($nu.home-dir | path join .ssh *.pub))
    | where { secret-is-plaintext $in } | each { open --raw $in | str trim } | uniq
}

# Adds the owner's ssh public keys to the Forgejo account; away from the LAN and wireguard it exits pending.
export def keys-register []: nothing -> nothing {
    let secret = secret-path keys forgejo.env
    if not (secret-is-plaintext $secret) { return }
    let f = env-file-load $secret
    let api = $"($f.FORGEJO_URL)/api/v1/user/keys"
    let auth = [Authorization $"token ($f.FORGEJO_TOKEN)"]

    let have = try { http get --max-time 10sec --headers $auth $api | get key | each { split row ' ' | get 1 } } catch {|e|
        print $"forgejo not reachable: ($e.msg)"
        exit $EXIT_PENDING
    }

    let added = keys-local | each {|key|
        let parts = $key | split row ' '
        if ($parts | length) < 2 or $parts.1 in $have { return true }
        let title = $parts | get --optional 2 | default $parts.0

        try {
            http post --max-time 10sec --content-type application/json --headers $auth $api {title: $"($title) (sys host | get hostname)", key: $key} | ignore
            true
        } catch {|e| print $"note: forgejo: ssh key ($title) not added: ($e.msg)"; false }
    }

    if not ($added | all { $in }) { error make {msg: "forgejo: not every ssh key was added"} }
}
