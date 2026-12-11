use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]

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
const UNIT_FILE = "/usr/lib/systemd/system/alloy.service"
const ETC = "/etc/alloy"

export def system [cfg: record] {
    let host = sys host | get hostname
    let credential = system-secret alloy $host

    if not ($UNIT_FILE | path exists) or $host not-in $HOMELAB.push.desktops { return [] }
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

    [
        (file-text $secret $password --mode "600" --then $restart)
        (file-text $args $ARGS --then $restart)
        (dropin $UNIT services/alloy-dotfiles.conf --name 10-dotfiles.conf --values {SECRET: $secret, ARGS: $args}
            --then $restart)
        # the drop-in's ConditionACPower keeps it off on battery; the journal cursor lets loki catch up on replug
        (ac-power-rules alloy $UNIT)
        (file-copy config/node-textfile.conf $TMPFILES --then [systemd-tmpfiles --create $TMPFILES])
        (file-copy scripts/desktop-metrics.nu $METRICS_BIN --mode 755)
        (unit-timer desktop-metrics.timer "Desktop health metrics every 5 minutes (system half)" --service --boot 2min
            --every 5min --enable --now)
        (file-render config/config.alloy ($ETC | path join config.alloy)
            {HOST: $host, PROMETHEUS: $HOMELAB.push.prometheus, LOKI: $HOMELAB.push.loki, TEXTFILE: $TEXTFILE_DIR}
            --then (unit-restart $UNIT --reload))
        (unit-enable $UNIT --now)
    ]
}

# The login's half of desktop-metrics, only once the system half made its directory.
export def link [cfg: record] {
    if not ($TEXTFILE_DIR | path exists) or not ($METRICS_BIN | path exists) { return [] }
    [
        (unit-timer desktop-metrics-user.timer "Desktop health metrics every 5 minutes (user half)" --service
            --startup 2min --every 5min --enable --now)
    ]
}
