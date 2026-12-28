use std/assert
use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]
use homelab.nu [LSCK0_SERVER_PLACEHOLDER lsck0-reachable lsck0-drop]

const FILESDB_TIMER = "pacman-filesdb-refresh.timer"
# pacman-contrib's: as an input it re-plans this verb once the install pass has put it in
const FILESDB_TIMER_FILE = $"/usr/lib/systemd/system/($FILESDB_TIMER)"

# early: pacman.conf and the mirror key precede the install pass; volatile: every run probes [lsck0] again
export const meta = {phase: early, packages: {pacman: [downgrade pacman-contrib yay]}, inputs: [$FILESDB_TIMER_FILE], volatile: true}

export const options = {
    yay_cache_days: {
        type: int
        default: 30
        doc: "Days an unused yay build cache dir may sit in $XDG_CACHE_HOME/yay before yay-cache-clean.timer deletes it, find -mtime argument"
        label: "Yay cache retention (days)"
        scope: user
    }
}

const SNAPSHOT = '^(\d{4}-\d{2}-\d{2})?$'

export def system [cfg: record] {
    let snapshot = $env.LSCK0_SNAPSHOT? | default ""
    if not ($snapshot =~ $SNAPSHOT) { error make {msg: $"pacman: lsck0_snapshot '($snapshot)' is not YYYY-MM-DD"} }

    let suffix = if $snapshot == "" { "" } else { $"/($snapshot)" }
    let server = $HOMELAB.mirror.lsck0 | str replace --regex '/\$arch$' $"($suffix)/$$arch"
    assert ($suffix == "" or ($server | str contains $"($suffix)/")) $"pacman: ($server) leaves out the snapshot ($snapshot)"
    let template = open --raw config/pacman.conf
    assert ($template | str contains $LSCK0_SERVER_PLACEHOLDER) "pacman: pacman.conf has no place for the mirror"
    # every package runs as root
    assert ($template !~ '(?m)^SigLevel\s*=.*(Never|Optional TrustAll)') "pacman: pacman.conf takes an unsigned package"
    let conf = $template | str replace $LSCK0_SERVER_PLACEHOLDER $server

    # off the lab an unreachable [lsck0] fails every sync, so it waits out; on the lab an outage must show
    let conf = if (platform-has homelab) or (lsck0-reachable) { $conf } else {
        print "note: pacman: the homelab mirror does not answer, [lsck0] left out until it does"
        $conf | lsck0-drop
    }

    [
        (step trust)
        (file-text /etc/pacman.conf $conf)
        (files-into /etc/pacman.d/hooks ...(glob config/hooks/*.hook))
        # pacman -F's database, which names the package of a missing command (cause.nu)
        (if ($FILESDB_TIMER_FILE | path exists) {
            [(dropin pacman-filesdb-refresh.service services/filesdb-retry.conf) (unit-enable $FILESDB_TIMER --now)]
        })
        # the weekly timer's first run is up to a week out; until then a fresh install names no package
        (exec filesdb [pacman -Fy] --creates /var/lib/pacman/sync/core.files --network)
    ]
}

# Locally signs archrepo.asc's key, read in a throwaway gpg home so no /root/.gnupg stays behind.
export def trust []: nothing -> nothing {
    let listing = tmp-dir-run {|home| ^gpg --homedir $home --show-keys --with-colons config/archrepo.asc | lines }
    # --add takes the whole file into pacman's ring, only the first key gets my signature
    assert equal ($listing | where $it starts-with "pub:" | length) 1 "pacman: archrepo.asc holds more than the one key"
    let fingerprint = ($listing | parse "fpr:{rest}"
            | get --optional 0.rest | default "" | split row ":" | get --optional 8)

    if ($fingerprint | is-empty) { error make {msg: "pacman: no fingerprint in archrepo.asc"} }

    ^pacman-key --add config/archrepo.asc
    ^pacman-key --lsign-key $fingerprint
}

export def link [cfg: record] {
    [
        (files-into (xdg config pacman) config/makepkg.conf)
        (unit-timer yay-cache-clean.timer "Weekly yay cache cleanup" --service --values {CACHE_DAYS: $cfg.yay_cache_days}
            --calendar weekly --enable --now)
        (shell-aliases pacman)
    ]
}
