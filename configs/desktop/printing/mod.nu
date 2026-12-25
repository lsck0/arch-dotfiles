use module.nu *
use std/assert

export const meta = {
    # cups also arrives under wsl, as a dependency of hermes-agent, where windows owns the printers
    native_only: [system]
    packages: {
        pacman: [cups cups-pdf cups-pk-helper ipp-usb print-manager sane sane-airscan simple-scan system-config-printer]
    }
}

export const options = {
    # programs reading libpaper take theirs from LC_PAPER (core/locale)
    page_size: {
        type: string
        default: "A4"
        choices: [A3 A4 A5 Letter Legal]
        doc: "Default paper of every queue (PPD PageSize)"
        label: "Paper size"
    }
}

# root-only (0700): a user planning the system layer would not find it on PATH
const CUPSD = "/usr/bin/cupsd"
const PDF_QUEUE = "PDF"
const SYNC = "/usr/local/bin/printers-sync"
# after 90-anonymous-persona, which starts avahi on a home up
const DISPATCHER = "/etc/NetworkManager/dispatcher.d/95-printers-sync"
const NSSWITCH = "/etc/nsswitch.conf"
const NSSWITCH_HOSTS = "hosts: mymachines mdns_minimal [NOTFOUND=return] resolve [!UNAVAIL=return] files myhostname dns"

export def system [cfg: record] {
    if not ($CUPSD | path exists) { return [] }

    # dispatchers run in name order, and the sync needs the avahi 90-anonymous-persona starts
    assert (($DISPATCHER | path basename) > "90-anonymous-persona") $"printing: ($DISPATCHER) runs before avahi is up"
    let unit = open --raw services/printers-sync.service
    assert ($unit | str contains $"ExecStart=($SYNC)\n") $"printing: the home connect runs another script than ($SYNC)"
    assert ($NSSWITCH_HOSTS =~ '^hosts: .*mdns_minimal \[NOTFOUND=return\] resolve ') $"printing: no .local lookup in ($NSSWITCH_HOSTS)"
    let sync = file-render scripts/printers-sync.nu $SYNC {PAGE_SIZE: $cfg.page_size} --mode 755
    assert ($sync.content !~ '@[A-Z_]+@') "printing: printers-sync keeps a placeholder"

    [
        $sync
        (unit-enable cups.socket)
        (unit-file services/printers-sync.service)
        (file-copy scripts/printers-dispatcher.nu $DISPATCHER --mode 755)
        # mdns host lookup, for the printers' .local names; the rest of the file stays the package's
        (file-text $NSSWITCH (open --raw $NSSWITCH | str replace --regex --multiline '^hosts:.*$' $NSSWITCH_HOSTS))
        (step queues $cfg.page_size)
    ]
}

# The stdout of a cups client in the C locale: lpstat and lpoptions translate the lines this module parses.
def --wrapped cups-out [cmd: string, ...args: string]: nothing -> string {
    assert ($cmd in [lpstat lpoptions]) $"printing: ($cmd) is no reader, its failure would pass as empty output"
    with-env {LC_ALL: C} { ^$cmd ...$args | complete | get stdout }
}

def queue-pdf []: nothing -> bool {
    assert ($PDF_QUEUE =~ '^[A-Za-z0-9_-]+$') $"printing: ($PDF_QUEUE) is no queue name"
    # -v, not -p: -p also answers for a temporary destination cups discovered under the same name
    (cups-out lpstat -v) =~ $"\(?m\)^device for ($PDF_QUEUE): "
}

# Sets PageSize on every permanent queue whose default differs, a driverless printer often answers Letter.
def queues-page-size [page_size: string]: nothing -> nothing {
    # it stands in the regex below
    assert ($page_size =~ '^\w+$') $"printing: ($page_size) is no PPD PageSize"
    let names = cups-out lpstat -v | parse --regex '(?m)^device for (?<name>[^:]+): ' | get name
    assert ($names | all { $in !~ '[\s:]' }) $"printing: lpstat's lines no longer read as queues: ($names | str join ' ')"

    for name in $names {
        let sizes = cups-out lpoptions -p $name -l | lines | where $it =~ '^PageSize/'
        if ($sizes | is-empty) or ($sizes.0 =~ $"\\s\\*($page_size)\(\\s|$\)") { continue }

        if (^lpadmin -p $name -o $"PageSize=($page_size)" | complete).exit_code != 0 {
            log-warn $"printing: ($name) keeps its default paper, it takes no PageSize=($page_size)"
        }
    }
}

# Adds the PDF queue and a queue per driverless printer found now, and sets every queue's default paper.
export def queues [page_size: string]: nothing -> nothing {
    assert ($page_size in $options.page_size.choices) $"printing: no paper size ($page_size)"
    # the system verb enables cups.socket, but nothing starts it before the next boot
    ^systemctl start cups.socket

    # the PDF queue marks first install: after it, mdns discovery is the NM dispatcher's, on home connect
    if (queue-pdf) { queues-page-size $page_size; return }

    ^lpadmin -p $PDF_QUEUE -v cups-pdf:/ -m CUPS-PDF_opt.ppd -E
    try { ^$SYNC } catch { log-warn "printing: some printers found over mdns got no queue, see above" }

    # cups keeps the ipp:// URI a dnssd one resolved to
    if (cups-out lpstat -v) !~ ' (dnssd|ipps?)://' {
        log-info "printing: no driverless printer queue yet, the next home connect that finds a printer adds one"
    }

    if not (queue-pdf) { error make {msg: $"printing: no ($PDF_QUEUE) queue"} }
    queues-page-size $page_size
}
