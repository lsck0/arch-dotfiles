use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]
use std/assert

const CRED = "/etc/samba/homelab.cred"
const CRED_KEYS = '^(username|password|domain)='

export const meta = {packages: {pacman: [cifs-utils]}, inputs: [$CRED], secrets: [samba-homelab]}

export const options = {
    share: {
        type: string
        default: $HOMELAB.nas.smb
        doc: "The homelab NAS's smb share mounted at /mnt/homelab (//host/share)"
    }
}

export def system [cfg: record] {
    if not (platform-has homelab) { return [] }
    let secret = system-secret samba-homelab
    let present = $secret | path exists
    assert ($HOMELAB.nas.smb =~ '^//[^/]+/[^/]+$') $"nas: ($HOMELAB.nas.smb) is no //host/share"

    if $present {
        let lines = open --raw $secret | lines | where $it != ""
        if ($lines | any { $in !~ $CRED_KEYS }) or not ($lines | any { str starts-with "password=" }) {
            error make {msg: $"nas: samba-homelab is not a username=/password=/domain= credentials file, keeping ($CRED)"}
        }
    } else if not ($CRED | path exists) {
        log-info "nas: no samba-homelab secret yet, the homelab mount stays off"
        return []
    }

    [
        # installed, not owned: a run with locked secrets never takes the credentials away
        (if $present and (try { open --raw $CRED } catch { "" }) != (open --raw $secret) {
            exec homelab-cred [install -Dm600 -o root -g root $secret $CRED]
        })
        # the share, then the tokens the lab mints for this desktop once lab.json names their share
        ([
            [name share what options];
            # seal encrypts each write into one contiguous buffer: 4 MiB wsize needs order-9 pages that fail under
            # memory pressure
            [homelab $cfg.share "NAS homelab share" "file_mode=0660,dir_mode=0770,wsize=1048576"]
            # the lab's minted tokens (grafana-claude.token): read-only, root's and wheel's only
            [labtokens $HOMELAB.nas.tokens? "the homelab's token share" "ro,file_mode=0440,dir_mode=0550"]
        ] | where share != null | each {|m|
            assert not ($m.name | str contains "-") $"nas: systemd reads a dash in mnt-($m.name).mount as a slash"
            let values = {NAME: $m.name, SHARE: $m.share, CRED: $CRED, WHAT: $m.what, OPTIONS: $m.options}
            [
                (unit-file services/mnt.mount --name $"mnt-($m.name).mount" --values $values)
                (unit-file services/mnt.automount --name $"mnt-($m.name).automount" --values $values --enable --now)
            ]
        })
    ]
}
