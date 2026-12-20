#!/usr/bin/env -S setpriv --pdeathsig TERM nu --no-config-file

const HERE = path self | path expand | path dirname
use ($HERE | path join ../../../scripts/lib/shell.nu) [epoch-now]

const LAB_RELATIVE = "src/generated/lab.json"
const LAB_SCHEMA = 1
const SEEN = "6h"
const CLIENT_WINDOW = "24h"
const CLIENT_ROWS = 8
# a day of access logs moves little in five minutes, and each refresh has loki parse it five times
const CLIENT_REFRESH = 5min
const UNKNOWN_VM_ID = 100000
const ORDER_UNLISTED = 1000
const WEB_PORTS = [80 443]
const STATUS_CLASSES = [2xx 3xx 4xx 5xx]
const FETCH_TIMEOUT = 5sec
const PROBE_TIMEOUT = 3sec
const GIB = 1073741824
# mc-gate and mc-metrics on the minecraft guest (the one the route of this name reaches): one series per server label,
# the phase series also for parked servers
const MC_ROUTE = "minecraft"
# the guest running prometheus and grafana, whose link is the dashboard
const COLLECTOR_ROLE = "collector"
const MC_TICKS_PER_S = 20
const MS_PER_S = 1000
const MC_FAILURE_WINDOW = "1h"
# the lab answers only on a home link (base/networkmanager's 70-home-network lists them here) or through wg0
const HOME_NETWORK = "/run/home-network"
const WG_LINK = "/sys/class/net/wg0"
# the panel's links: the guest holding the lab-wide role (lab.json guests.roles), then its route of that name
const LINK_ROLES = {homepage: {role: dashboard, route: homepage}, nas: {role: nas, route: nas}}
const AGENT_FAMILY = (
    '{{ if or (contains "bot" .ua) (contains "Bot" .ua) (contains "crawl" .ua) (contains "spider" .ua) }}bot'
    + '{{ else if contains "Edg/" .ua }}Edge'
    + '{{ else if contains "Chrome/" .ua }}Chrome'
    + '{{ else if contains "Firefox/" .ua }}Firefox'
    + '{{ else if contains "Safari/" .ua }}Safari'
    + '{{ else if or (contains "Go-http" .ua) (contains "connect-go" .ua) }}Go'
    + '{{ else if or (contains "curl" .ua) (contains "Wget" .ua) }}curl'
    + '{{ else }}other{{ end }}'
)

# A lab.json key the widget needs (schema 1): absent or empty is a lab fault, null with a warning naming it.
def lab-value [value: any, key: string]: nothing -> record {
    if ($value | describe) == string and $value != "" { return {value: $value, warning: null} }
    {value: null, warning: $"lab.json ($key) is ($value | to nuon), not a name"}
}

# The basic-auth header of a host:password login file for a base url: none while the file is absent (no secrets, or
# not applied yet), and none over plain http, where the login would cross the LAN readable
export def auth-headers [login_file: path, base: string]: nothing -> record {
    if not ($base | str starts-with "https://") or not ($login_file | path exists) { return {} }
    {Authorization: $"Basic (open --raw $login_file | decode utf-8 | str trim | encode base64)"}
}

def fetch [base: string, path: string, expr: string]: nothing -> record {
    # core/alloy's copy of this host's read login for the lab's prometheus and loki
    let login = $env.XDG_STATE_HOME? | default ($nu.home-dir | path join .local state) | path join homelab read-login
    http get --max-time $FETCH_TIMEOUT --headers (auth-headers $login $base) $"($base)($path)?({query: $expr} | url build-query)"
}

# The panel's sources from one lab.json: guests by address, zone prefixes, query apis and links.
export def source-load [lab: record]: nothing -> record {
    let guests = $lab.guests | transpose key guest | each {|g|
        {
            id: ($g.key | into int)
            name: ($g.guest.name | str replace -r $"^\\d+-\(?:($g.guest.zone)-)?" '')
            type: $g.guest.zone
            ip: $g.guest.ip
            powered: $g.guest.powered
            # off until asked: a demand guest's idle window (null when always on)
            onDemand: (($g.guest.idle? | default null) != null)
            roles: ($g.guest.roles? | default [])
            vm: ($g.guest | get --optional vm)
        }
    }
    # a vm's link is a page at a route's root; a narrower path is an api or a door (registry-api /v2, ntfy-api /v1),
    # and a route lab.json marks page: false is a feed, api or sync endpoint (cal, tasks): absent counts as a page
    let urls = $lab.routes | transpose route r | where r.protocol == http and ($it.r.path? | default "/") == "/" and ($it.r.page? | default true) | each {|route|
        let vm = $guests | where id == $route.r.vmid | get 0?
        if $vm != null {
            {id: $vm.id, named: ($route.route != $vm.name), web: ($route.r.port not-in $WEB_PORTS), route: $route.route, host: $route.r.host}
        }
    } | sort-by named web route | uniq-by id | each {|r| {id: $r.id, url: $"https://($r.host)"} }
    let monitoring = $lab.monitoring
    let dashboard = $monitoring.grafana + $monitoring.dashboard
    let collector = $guests | where $COLLECTOR_ROLE in $it.roles | get 0?
    let vms = $guests | each {|vm|
        let url = $urls | where id == $vm.id | get 0?.url | default ""
        $vm | insert url (if $vm.id == $collector.id? { $dashboard } else { $url })
    }
    let node_job = lab-value ($monitoring | get --optional nodeJob) monitoring.nodeJob
    # a lab without the route has no minecraft guest: no selector, no rows
    let mc_vmid = $lab.routes | get --optional $MC_ROUTE | get --optional vmid
    let mc_guest = if $mc_vmid == null { null } else { $guests | where id == $mc_vmid | get 0? }
    let mc_vm = if $mc_guest == null { null } else { lab-value $mc_guest.vm $"guests.($mc_guest.id).vm" }
    let warnings = [
        (if $collector == null { $"lab.json: no guest holds role ($COLLECTOR_ROLE), the dashboard link is missing" })
        (if $mc_vmid != null and $mc_guest == null { $"lab.json: route ($MC_ROUTE) reaches no guest ($mc_vmid)" })
        $node_job.warning
        $mc_vm.warning?
    ] | compact
    let by_ip = $vms | where ip != null and ip != "" | each {|vm| [$vm.ip $vm] } | into record
    let router = $vms | where type == router | get 0?
    let by_ip = if $router == null { $by_ip } else {
        $lab.zones | values | reduce --fold $by_ip {|zone, acc| $acc | upsert $zone.router $router }
    }
    let holder = {|role| $vms | where $role in $it.roles | get 0? }
    let link = {|spec|
        let vm = do $holder $spec.role
        if $vm == null { return "" }
        let route = $lab.routes | get --optional $spec.route
        if $route != null and $route.vmid? == $vm.id and $route.protocol? == http { $"https://($route.host)" } else { $vm.url }
    }
    let nas = do $holder $LINK_ROLES.nas.role
    {
        infra: ($lab.infra | select name href ping | each { default "" href | default "" ping })
        loki: $monitoring.loki
        ingress: $monitoring.accessLog
        domain: $lab.domain
        by_ip: $by_ip
        subnets: ($lab.zones | items {|name, zone| [$name ($zone.subnet | str replace -r '\.\d+/\d+$' '')] } | into record)
        host_ip: $lab.proxmox.ip
        prometheus: $monitoring.prometheus
        node_job: $node_job.value
        mc_selector: (if $node_job.value != null and $mc_vm.value? != null { $'{job="($node_job.value)",vm="($mc_vm.value)"}' })
        warnings: $warnings
        nas_ip: ($nas.ip? | default "")
        # the devices with syncthing backups on the NAS, in the lab's order
        devices: ($lab.nas?.syncthingFolders? | default [] | get device | uniq)
        links: {
            homepage: (do $link $LINK_ROLES.homepage)
            dashboard: $dashboard
            alerts: $"($monitoring.grafana)/alerting/list"
            proxmox: $lab.proxmox.url
            nas: (do $link $LINK_ROLES.nas)
        }
    }
}

def vm-for [instance: string, src: record]: nothing -> record {
    let ip = $instance | str replace -r ':[^:]*$' ''
    if $ip == $src.host_ip {
        return {id: 0, name: proxmox, url: $src.links.proxmox, onDemand: false, type: router}
    }
    let vm = $src.by_ip | get -o $ip
    if $vm != null { return $vm }
    let zone = $src.subnets | transpose zone prefix | where {|z| $ip | str starts-with $"($z.prefix)." } | get 0?.zone

    {id: $UNKNOWN_VM_ID, name: $ip, url: "", onDemand: false, type: ($zone | default "")}
}

def count-human []: number -> string {
    let n = $in

    if $n < 1000 { $n | into int | into string } else if $n < 10000 {
        $"($n / 1000 | into string --decimals 1)k"
    } else if $n < 1000000 { $"($n / 1000 | into string --decimals 0)k" } else {
        $"($n / 1000000 | into string --decimals 1)M"
    }
}

def bars [scale?: number]: list<any> -> list<any> {
    let rows = $in
    let top = $scale | default ($rows.count | append 0 | math max)
    $rows | each {|r| {name: $r.name, count: ($r.count | count-human), pct: (if $top > 0 { 100 * $r.count / $top | math round | into int } else { 0 })} }
}

def clients [src: record]: nothing -> record {
    if ($src.loki | is-empty) or ($src.ingress | is-empty) { return {} }
    let stream = $'{job="traefik-access", host="($src.ingress)"}'
    let instant = {|expr|
        let body = fetch $src.loki /loki/api/v1/query $expr
        if $body.status? == success { $body.data.result } else { [] }
    }
    let ranked = {|expr, label, fallback|
        do $instant $expr | each {|r| {name: ($r.metric | get -o $label | default -e $fallback), count: ($r.value.1 | into float)} }
        | sort-by count --reverse | first $CLIENT_ROWS | bars
    }
    let countries = do $ranked $"topk\(($CLIENT_ROWS), sum by \(country) \(count_over_time\(($stream)[($CLIENT_WINDOW)])))" country direct
    let agents = (do $ranked
        $"topk\(($CLIENT_ROWS), sum by \(agent) \(count_over_time\(($stream) | json ua=`[\"request_User-Agent\"]` | label_format agent=`($AGENT_FAMILY)` [($CLIENT_WINDOW)])))"
        agent other)
    let suffix = if ($src.domain | is-empty) { "" } else { $".($src.domain)" }
    let hosts = do $ranked $"topk\(($CLIENT_ROWS), sum by \(h) \(count_over_time\(($stream) | json h=\"RequestHost\" [($CLIENT_WINDOW)])))" h direct
    | update name {|h|
        if $suffix != "" and ($h.name | str ends-with $suffix) { $h.name | str replace $suffix "" } else if $h.name =~ '^\d' { "by address" } else { $h.name }
    }
    let by_status = do $instant $"sum by \(status) \(count_over_time\(($stream)[($CLIENT_WINDOW)]))" | each {|r|
        let code = $r.metric.status? | default ""
        {class: (if $code =~ '^\d' { $"($code | str substring 0..0)xx" } else { "?" }), count: ($r.value.1 | into float)}
    } | group-by class | transpose class rows | each {|g| [$g.class ($g.rows.count | math sum)] } | into record
    let total = $by_status | values | append 0.0 | math sum
    let visitors = do $instant $"count\(count by \(ip) \(count_over_time\(($stream) | json ip=\"ClientHost\" [($CLIENT_WINDOW)])))" | get 0?.value.1 | default 0 | into float
    let traffic = [[name count]; [requests $total] [visitors $visitors]]
    | append ($STATUS_CLASSES | each {|c| {name: $c, count: ($by_status | get -o $c | default 0.0)} })
    | bars $total
    let traffic = $traffic | first 2 | update pct 0 | append ($traffic | skip 2)

    {window: $CLIENT_WINDOW, countries: $countries, agents: $agents, hosts: $hosts, traffic: $traffic}
}

def by-device []: list<record> -> record {
    reduce --fold {} {|row, acc| $acc | upsert ($row.metric.device? | default "") $row.value }
}

# One row per lab device from the NAS's syncthing and the router's wireguard series: ages in minutes, null unseen.
export def devices-from [devices: list<string>, series: record, now_s: number]: nothing -> list<record> {
    let by = $series | items {|name, rows| {$name: ($rows | by-device)} } | into record
    let age = {|stamp| if $stamp == null or $stamp <= 0 { null } else { [0 (($now_s - $stamp) / 60 | into int)] | math max } }
    $devices | each {|device|
        let completion = $by.completion | get --optional $device
        {
            name: $device
            connected: (($by.connected | get --optional $device | default 0) == 1)
            seenMin: (do $age ($by.lastSeen | get --optional $device))
            handshakeMin: (do $age ($by.handshake | get --optional $device))
            completionPct: (if $completion != null { $completion * 100 | math floor | into int })
            needBytes: ($by.need | get --optional $device | default 0 | into int)
        }
    }
}

def by-server []: list<record> -> record {
    reduce --fold {} {|row, acc| $acc | upsert ($row.metric.server? | default "") $row.value }
}

# One row per server, running first; worst TPS from the slowest dimension, else the mean tick (vanilla).
export def minecraft-from [series: record]: nothing -> list<record> {
    let phases = $series.phase | reduce --fold {} {|row, acc|
        let server = $row.metric.server? | default ""
        if $server == "" { return $acc }
        let current = $acc | get -o $server
        if $row.value == 1 { $acc | upsert $server ($row.metric.phase? | default unknown) } else if $current == null { $acc | upsert $server unknown } else { $acc }
    }
    # every other series as server -> value
    let by = $series | reject phase | items {|name, rows| {$name: ($rows | by-server)} } | into record
    $phases | items {|server, phase|
        let running = $phase == running
        let measured = $running and ($by.metricsUp | get -o $server) == 1
        let tick_ms = $by.tickMean | get -o $server
        let tps = if not $measured { null } else if $server in $by.dimensionTps { $by.dimensionTps | get $server } else if $tick_ms != null and $tick_ms > 0 {
            [$MC_TICKS_PER_S ($MS_PER_S / $tick_ms)] | math min
        }
        {
            name: $server
            phase: $phase
            players: ($by.players | get -o $server | default 0 | into int)
            tps: (if $tps != null { $tps | math round --precision 1 })
            memUsedBytes: (if $measured { $by.memUsed | get -o $server })
            memLimitBytes: (if $measured { $by.memLimit | get -o $server })
            startFailures: ($by.startFailures | get -o $server | default 0 | math ceil | into int)
        }
    } | sort-by {|s| if $s.phase == running { 0 } else { 1 } } name
}

def sample [src: record]: nothing -> record {
    if $src.error? != null { return {ok: false, error: $src.error} }
    # without the node job (a lab fault, warned in source-load) no guest's up can be asked
    if ($src.by_ip | is-empty) or ($src.prometheus | is-empty) or $src.node_job == null { return {ok: false, error: source} }
    # away without the tunnel every fetch would only run into its timeout
    if not ($HOME_NETWORK | path exists) and not ($WG_LINK | path exists) { return {ok: false, error: away} }
    let query = {|expr| fetch $src.prometheus /api/v1/query $expr | get -o data.result | default [] | each {|r| {metric: $r.metric, value: ($r.value.1 | into float)} } }
    let scalar = {|expr| do $query $expr | get 0?.value }
    let now_s = epoch-now
    let up = $'up{job="($src.node_job)"}'
    let seen = $"($up) and on\(instance) max_over_time\(($up)[($SEEN)]) > 0"
    let services = do $query $seen | reduce --fold {} {|row, acc|
        let vm = vm-for ($row.metric.instance? | default "") $src
        if $vm.powered? == false or ($row.value != 1 and $vm.id == $UNKNOWN_VM_ID) { return $acc }
        let key = $"($vm.id)/($vm.name)"
        let up = ($acc | get -o $key | get -o up | default false) or $row.value == 1
        $acc | upsert $key ($vm | select id name url onDemand | insert group (if $vm.type? == router { "infra" } else { $vm.type? | default -e internal }) | insert up $up)
    }
    let services = $src.infra | enumerate | reduce --fold $services {|item, acc|
        let infra = $item.item
        let ip = $infra.ping | default -e $infra.href | parse -r '^\w+://(?<ip>[^/:]+)' | get 0?.ip
        let vm = if $ip == null { null } else { vm-for $ip $src }
        let key = if $vm != null and ($"($vm.id)/($vm.name)" in $acc) { $"($vm.id)/($vm.name)" } else { $"infra/($infra.name)" }
        let known = if $key in $acc { $acc | get $key } else {
            {
                id: -1, url: "", onDemand: false
                up: (if ($infra.ping | is-empty) { null } else {
                    try { http get --full --allow-errors --insecure --max-time $PROBE_TIMEOUT $infra.ping | ignore; true } catch { false }
                })
            }
        }
        $acc | upsert $key ($known | upsert name ($infra.name | str lowercase) | upsert group infra | upsert order $item.index
            | upsert url ($infra.href | default -e $known.url))
    }
    let target_name = {|target|
        let vmid = $target | parse -r '^vm-(?<id>\d+)$' | get 0?.id
        let vm = if $vmid != null {
            $src.by_ip | values | where id == ($vmid | into int) | get 0?
        } else if $target =~ '^\d+\.\d+\.\d+\.\d+' { vm-for $target $src }
        if $vm == null { {name: $target, disabled: false} } else { {name: $vm.name, disabled: ($vm.powered? == false)} }
    }
    let alerts = try { do $query homelab_alert_firing } catch { [] } | each {|alert|
        let target = if ($alert.metric.target? | is-empty) { {name: "", disabled: false} } else { do $target_name $alert.metric.target }
        if not $target.disabled {
            {name: ($alert.metric.alertname? | default alert), target: $target.name, minutes: ([0 (($now_s - $alert.value) / 60 | into int)] | math max)}
        }
    } | sort-by minutes
    let services = $services | values | sort-by {|s| $s.order? | default $ORDER_UNLISTED } id name
    let mc = {|expr| do $query ($expr | str replace -a SELECTOR $src.mc_selector) }
    let minecraft = if $src.mc_selector == null { [] } else { try {
        minecraft-from {
            phase: (do $mc "homelab_mc_phaseSELECTOR")
            players: (do $mc "homelab_mc_playersSELECTOR")
            dimensionTps: (do $mc "min by (server) (homelab_mc_dimension_tpsSELECTOR)")
            tickMean: (do $mc "homelab_mc_tick_mean_msSELECTOR")
            memUsed: (do $mc "homelab_mc_container_memory_bytesSELECTOR")
            memLimit: (do $mc "homelab_mc_container_memory_limit_bytesSELECTOR")
            metricsUp: (do $mc "homelab_mc_metrics_upSELECTOR")
            startFailures: (do $mc $"sum by \(server) \(increase\(homelab_mc_start_failures_totalSELECTOR[($MC_FAILURE_WINDOW)]))")
        }
    } catch { [] } }

    let devices = if ($src.devices? | default [] | is-empty) { [] } else { try {
        devices-from $src.devices {
            connected: (do $query "max by (device) (homelab_syncthing_device_connected)")
            lastSeen: (do $query "max by (device) (homelab_syncthing_device_last_seen_timestamp_seconds)")
            handshake: (do $query "max by (device) (homelab_wireguard_peer_last_handshake_timestamp_seconds)")
            completion: (do $query "min by (device) (homelab_syncthing_folder_completion_ratio)")
            need: (do $query "sum by (device) (homelab_syncthing_folder_need_bytes)")
        } $now_s
    } catch { [] } }

    let host = $'instance="($src.host_ip):9100"'
    let nas = $'instance="($src.nas_ip):9100",mountpoint="/"'
    let mem_total = do $scalar $"node_memory_MemTotal_bytes{($host)}"
    let mem_avail = do $scalar $"node_memory_MemAvailable_bytes{($host)}"
    let nas_free = do $scalar $"node_filesystem_avail_bytes{($nas)}"
    let nas_size = do $scalar $"node_filesystem_size_bytes{($nas)}"
    let backup = do $scalar "max(homelab_backup_last_success_timestamp_seconds)"
    let rounded = {|value, digits| if $value == null { null } else { $value | math round --precision $digits } }
    let rps = {|zone|
        let pattern = ($src.subnets | get $zone | str replace -a '.' '\\.') + '\\..*'
        do $rounded (do $scalar $"sum\(rate\(traefik_entrypoint_requests_total{instance=~\"($pattern)\"}[5m]))" | default 0) 2
    }
    {
        ok: true
        links: $src.links
        services: $services
        alerts: $alerts
        minecraft: $minecraft
        devices: $devices
        host: {
            cpuPct: (do $rounded (do $scalar $"100 * \(1 - avg\(rate\(node_cpu_seconds_total{mode=\"idle\",($host)}[5m])))") 0)
            memUsedGb: (if ($mem_total | default 0) != 0 and $mem_avail != null { do $rounded (($mem_total - $mem_avail) / $GIB) 1 })
            memTotalGb: (if ($mem_total | default 0) != 0 { do $rounded ($mem_total / $GIB) 0 })
            tempC: (do $rounded (do $scalar $"max\(node_hwmon_temp_celsius{($host)})") 0)
            uptimeH: (let uptime_s = do $scalar $"node_time_seconds{($host)} - node_boot_time_seconds{($host)}"; if $uptime_s != null { do $rounded ($uptime_s / 3600) 0 })
        }
        storage: {
            nasFreeGb: (if $nas_free != null { do $rounded ($nas_free / $GIB) 0 })
            nasTotalGb: (if $nas_size != null { do $rounded ($nas_size / $GIB) 0 })
            disksHealthy: (let healthy = do $scalar "sum(smartmon_device_smart_healthy)"; if $healthy != null { $healthy | into int })
            disksTotal: (let total = do $scalar "count(smartmon_device_smart_healthy)"; if $total != null { $total | into int })
            nvmeWearPct: (let wear = do $scalar "max(nvme_percentage_used_ratio)"; if $wear != null { do $rounded ($wear * 100) 0 })
            backupAgeMin: (if ($backup | default 0) != 0 { ($now_s - $backup) / 60 | into int })
        }
        traffic: {
            internalRps: (if internal in $src.subnets { do $rps internal })
            externalRps: (if external in $src.subnets { do $rps external })
            errorRps: (do $rounded (do $scalar 'sum(rate(traefik_entrypoint_requests_total{code=~"5.."}[5m]))' | default 0) 2)
        }
    }
}

# A missing lab.json is the quiet `source`; one the widget cannot read is a fault, its error starting with lab.json.
def source-open [lab_path: path]: nothing -> record {
    if not ($lab_path | path exists) { return {error: source} }
    let opened = try { {lab: (open $lab_path)} } catch {|error| {error: $"lab.json: ($error.msg)"} }
    if $opened.error? != null { return $opened }
    let lab = $opened.lab
    if ($lab | describe) !~ '^record' { return {error: "lab.json: not a record"} }
    if $lab.schema? != $LAB_SCHEMA { return {error: $"lab.json schema ($lab.schema? | default none), want ($LAB_SCHEMA)"} }

    try { source-load $lab } catch {|error| {error: $"lab.json: ($error.msg)"} }
}

# --clients adds the access-log breakdown, which only the open panel shows; --clients-age-s is the age of the one the
# caller holds, which a line leaves out until it is due
def main [interval_s: int = 30, --clients, --clients-age-s: int] {
    let lab_path = $env.HOMELAB_DIR? | default ($nu.home-dir | path join projects homelab) | path join $LAB_RELATIVE
    mut modified: any = null
    mut src: record = {error: source}
    mut breakdown: any = null
    mut breakdown_at: any = if $clients_age_s == null { null } else { (date now) - $clients_age_s * 1sec }

    loop {
        let stamp = try { ls -l $lab_path | get 0.modified } catch { null }

        if $stamp == null or $stamp != $modified {
            $src = source-open $lab_path
            $modified = $stamp
            # once per lab.json change, into the journal: stdout is the panel's json
            for warning in ($src.warnings? | default []) { ^logger --tag homelab-status --priority user.warning $warning }
        }

        let line = try { sample $src } catch {|error| {ok: false, error: $error.msg} }
        let line = if $clients and $line.ok {
            if $breakdown_at == null or (date now) - $breakdown_at >= $CLIENT_REFRESH {
                $breakdown = try { clients $src } catch { {} }
                $breakdown_at = date now
            }
            if $breakdown == null { $line } else { $line | insert clients $breakdown }
        } else { $line }
        print ($line | to json -r)
        sleep ($interval_s * 1sec)
    }
}
