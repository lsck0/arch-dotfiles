use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]
use ../../base/nftables/mod.nu [devtools-guard]
use std/assert

# grafana-alloy-bin, Grafana's own build: Arch's grafana-alloy lacks journal support, which loki.source.journal needs.
export const meta = {
    secrets: ["alloy/{host}"]
    # it pushes to the owner's lab alone
    owner_packages: {pacman: [grafana-alloy-bin]}
}

# desktop-metrics' textfile, made only where alloy pushes: the user half runs only when it exists
const TEXTFILE_DIR = "/var/lib/node-textfile"
const TMPFILES = "/etc/tmpfiles.d/node-textfile.conf"
const METRICS_BIN = "/usr/local/bin/desktop-metrics"
# the unit passes $CUSTOM_ARGS to `alloy run`; this file is read after the package's own, which sets it empty
const ARGS = "CUSTOM_ARGS=\"--disable-reporting\"\n"

const UNIT = "alloy.service"
# its UI and api, unauthenticated: the pipeline graph with every endpoint and argument
const UI_PORT = 12345
const UNIT_FILE = "/usr/lib/systemd/system/alloy.service"
const ETC = "/etc/alloy"

export def system [cfg: record] {
    let host = sys host | get hostname
    let credential = system-secret alloy $host

    if not ($UNIT_FILE | path exists) or $host not-in $HOMELAB.push.desktops { return [] }
    # the password goes with every push
    assert ($HOMELAB.push.prometheus | str starts-with "https://") $"alloy: metrics pushed in the clear to ($HOMELAB.push.prometheus)"
    assert ($HOMELAB.push.loki | str starts-with "https://") $"alloy: logs pushed in the clear to ($HOMELAB.push.loki)"
    # root-only; systemd hands it to the service as a credential, so the alloy user never reads a file of its own
    let secret = $ETC | path join push-password

    # a run with locked secrets is handed no credential: the password the last run wrote stays, the push not undone
    let password = if ($credential | path exists) {
        open --raw $credential | str trim | split row ":" | skip 1 | str join ":"
    } else if ($secret | path exists) {
        # a plan as the user is handed no credential and cannot read the password root wrote
        if not (is-admin) { return (root-decides $secret) }
        open --raw $secret
    } else {
        null
    }

    if $password == null { return [] }
    let args = $ETC | path join dotfiles.env
    let restart = unit-restart $UNIT --if-running

    let declared = [
        (file-text $secret $password --mode "600" --then $restart)
        (file-text $args $ARGS --then $restart)
        (dropin $UNIT services/alloy-dotfiles.conf --name 10-dotfiles.conf --values {SECRET: $secret, ARGS: $args}
            --then $restart)
        # the drop-in's ConditionACPower keeps it off on battery; the journal cursor lets loki catch up on replug
        (ac-power-rules alloy $UNIT)
        (file-copy config/node-textfile.conf $TMPFILES --then [systemd-tmpfiles --create $TMPFILES])
        (file-copy scripts/desktop-metrics.nu $METRICS_BIN --mode 755)
        # alloy, the textfile's only reader, is off on battery too
        (unit-timer desktop-metrics.timer "Desktop health metrics every 5 minutes (system half)" --service --boot 2min
            --every 5min --ac-power --enable --now)
        (file-render config/config.alloy ($ETC | path join config.alloy)
            {HOST: $host, PROMETHEUS: $HOMELAB.push.prometheus, LOKI: $HOMELAB.push.loki, TEXTFILE: $TEXTFILE_DIR}
            # no reload: right after a restart above, its SIGHUP kills alloy before it handles signals
            --then $restart)
        (unit-enable $UNIT --now)
        (devtools-guard alloy $UI_PORT)
    ]
    let targets = $declared | decls-flatten | get target
    assert equal ($targets | uniq --repeated) [] "alloy: two declarations write one target"
    $declared
}

# The login's half of desktop-metrics, only once the system half made its directory, and the lab's read login.
export def link [cfg: record] {
    assert ($TMPFILES | str starts-with "/etc/tmpfiles.d/") $"alloy: systemd-tmpfiles never reads ($TMPFILES) at boot"
    [
        (read-login (sys host | get hostname))
        (if ($TEXTFILE_DIR | path exists) and ($METRICS_BIN | path exists) {
            (unit-timer desktop-metrics-user.timer "Desktop health metrics every 5 minutes (user half)" --service
                --startup 2min --every 5min --enable --now)
        })
    ]
}

# The bar's basic-auth login for the lab's prometheus and loki: this host and the password alloy pushes with. The
# lab checks it against the same secret; the bar runs as the login and cannot read root's copy.
def read-login [host: string]: nothing -> any {
    if not (profile-has secrets) or $host not-in $HOMELAB.push.desktops { return null }
    let source = secret-path keys alloy $host
    assert not ($host | str contains ":") $"alloy: basic auth splits login and password at the colon in ($host)"
    # desktop/quickshell's homelab-status.nu reads it here
    let copy = xdg state homelab read-login
    # locked secrets keep the login the last unlocked run wrote, like the system half's push password
    let login = if (secret-is-plaintext $source) {
        let password = open --raw $source | decode utf-8 | str trim | split row ":" | skip 1 | str join ":"
        if $password == "" { return null }
        $"($host):($password)"
    } else if ($copy | path exists) {
        open --raw $copy | decode utf-8
    } else {
        return null
    }
    let file = file-text $copy $login --mode "600"
    assert equal $file.mode "600" "alloy: every local login could read the lab's password"
    $file
}
