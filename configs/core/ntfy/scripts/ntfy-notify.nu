#!/usr/bin/env -S nu --no-config-file
# forwards the homelab's ntfy topics to desktop notifications; lab.json names the topics

const REPO = path self ../../../..
use ($REPO | path join scripts lib secrets.nu) [secret-is-plaintext]
use ($REPO | path join scripts lib homelab.nu) [homelab-lab-read homelab-lab-path]
use ($REPO | path join platforms homelab.nu) [HOMELAB]
use ($REPO | path join scripts lib state.nu) [save-atomic xdg]

const TOKEN_FILE = $REPO | path join configs secrets keys ntfy-desktop-token
const MAX_REPLAY = 1hr
# keepalive is 45s: under a byte a second over 90s is a dead connection
const IDLE_S = 90
const NO_TOPICS_WAIT = 5min
const BACKOFF_MIN_S = 2
# off the lab every attempt is a resolve and a connect that wake the radio
const BACKOFF_MAX_S = 300
# last-id only has to stay younger than MAX_REPLAY
const LAST_ID_REFRESH = 10min
const HEALTHY = 2min
const ALERT_LINES_MAX = 5
const GLYPH_HOMELAB = "\u{f048d}"
const GLYPH_NTFY = "\u{f009e}"
# ntfy's own 1-5 priority scale, 3 the default
const PRIORITY_DEFAULT = 3
const PRIORITY_CRITICAL_MIN = 5
const PRIORITY_LOW_MAX = 2
const NOTIFICATIONS = [
    --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications
    --method org.freedesktop.Notifications.CloseNotification
]

def state-dir []: nothing -> path {
    xdg state ntfy-notify
}

# The ntfy server and desktop topics: the checkout's lab.json, else the committed render, so a missing checkout or a
# schema bump never silences alerts. reason says why the checkout's was not used.
def lab-ntfy []: nothing -> record {
    let read = homelab-lab-read
    if $read.lab != null { return {ntfy: $read.lab.ntfy, reason: null} }
    {ntfy: $HOMELAB.ntfy, reason: $read.reason}
}

# The topics of ntfy less denied, null without any left.
def subscription [ntfy: record, denied: list<string> = []]: nothing -> any {
    let topics = $ntfy.desktop | where $it not-in $denied
    if ($topics | is-empty) { return null }
    {server: $ntfy.url, topics: $topics}
}

# Says once per reason why the checkout's lab.json is not read: a log line, and a notification unless it is only
# absent (a machine without the homelab checkout runs on the committed render by design).
def lab-reason-report [reason: any, reported: any]: nothing -> any {
    if $reason == null or $reason == $reported { return $reason }
    print --stderr $"ntfy-notify: lab.json not read \(($reason)\), using the committed ($HOMELAB.ntfy.url) topics"

    if not ($reason starts-with "absent:") {
        let body = $"($reason)\nalerts follow the committed topics; pull the homelab checkout or update the dotfiles"
        notify-send ntfy-notify $GLYPH_NTFY normal "homelab lab.json not read" $body "" | ignore
    }

    $reason
}

# The topics of sub refused (403), asked one by one: one refused topic fails the whole multi-topic stream.
def topics-refused [sub: record, token: string]: nothing -> list<string> {
    $sub.topics | where {|topic|
        let url = $"($sub.server)/($topic | url encode)/json?poll=1&since=latest"
        let code = (
            $"Authorization: Bearer ($token)\n" | ^curl --silent --output /dev/null --write-out "%{http_code}"
                --max-time 10 --header "User-Agent: ntfy-notify" --header @- $url | complete | get stdout | str trim
        )

        $code == "403"
    }
}

def modified [file: any]: nothing -> any {
    if $file != null and ($file | path exists) { ls --directory $file | get 0.modified }
}

def token-read []: nothing -> string {
    if not (secret-is-plaintext $TOKEN_FILE) { return "" }
    open --raw $TOKEN_FILE | decode utf-8 | str trim
}

# The url when it is a plain https link, else empty: it reaches xdg-open, so no file:, custom scheme or option.
def https [url: any]: nothing -> string {
    if ($url | describe) != string or not ($url starts-with "https://") or $url =~ '[\s\x00-\x1f]' { return "" }
    let host = try { $url | url parse | get host } catch { "" }
    if $host == "" { "" } else { $url }
}

def alert-summary [payload: record]: nothing -> record {
    let alerts = $payload.alerts
    let firing = $payload.status? == "firing"
    let names = $alerts | each {|a| $a.labels?.alertname? | default alert } | uniq | sort
    let state = if $firing { "firing" } else { "resolved" }
    let lines = $alerts | first $ALERT_LINES_MAX
        | each {|a| $a.annotations?.summary? | default ($a.labels?.instance? | default "") }

    {
        title: (if ($names | length) == 1 { $"($names.0) ($state)" } else { $"($alerts | length) alerts ($state)" })
        body: ($lines | where $it != "" | str join "\n")
        urgency: (if $firing and ($alerts | any { $in.labels?.severity? == critical }) { "critical" } else { "normal" })
        click: ($alerts | each {|a| https $a.generatorURL? } | where $it != "" | get --optional 0 | default "")
    }
}

def group-key [payload: record]: nothing -> string {
    let key = $payload.groupKey?
    if ($key | describe) == string and $key != "" { return $key }
    $payload.alerts | each {|a| $"($a.labels?.alertname? | default alert)@($a.labels?.instance? | default '')" }
        | sort | str join "|"
}

def alerts-open-read []: nothing -> record {
    let opened = try { open (state-dir | path join open-alerts.json) } catch { {} }
    if ($opened | describe) =~ '^record' { $opened } else { {} }
}

def notify-send [
    app: string, glyph: string, urgency: string, title: string, body: string, click: string, replaces: int = 0
]: nothing -> int {
    let escaped = $body | str replace --all "&" "&amp;" | str replace --all "<" "&lt;" | str replace --all ">" "&gt;"

    let argv = (
        [-a $app -u $urgency -p -h $"string:lsck0-glyph:($glyph)"]
        ++ (if $replaces != 0 { [-r ($replaces | into string)] } else { [] })
        ++ (if $click != "" { [-h $"string:lsck0-exec-argv:([xdg-open $click] | to json --raw)"] } else { [] })
        ++ [$title $escaped]
    )

    let sent = ^notify-send ...$argv | complete

    if $sent.exit_code != 0 {
        print --stderr $"($app) ($title): not shown: ($sent.stderr | str trim)"
        return 0
    }

    $sent.stdout | str trim | into int
}

def notify [msg: record]: nothing -> nothing {
    let text = $msg.message? | default ""
    let payload = try { $text | from json } catch { null }

    if ($payload | describe) =~ '^record' and ($payload.alerts? | describe) =~ '^(list|table)' {
        let summary = alert-summary $payload
        let key = group-key $payload
        let opened = alerts-open-read
        let previous = $opened | get --optional $key | default 0
        let opened = $opened | reject --optional $key

        let opened = if $payload.status? == "firing" {
            let id = notify-send homelab $GLYPH_HOMELAB $summary.urgency $summary.title $summary.body $summary.click $previous
            if $id != 0 { $opened | insert $key $id } else { $opened }
        } else {
            # an alert I already dismissed has no notification left to close
            if $previous != 0 { do { ^gdbus call ...$NOTIFICATIONS ($previous | into string) } | complete | ignore }
            notify-send homelab $GLYPH_HOMELAB normal $summary.title $summary.body $summary.click | ignore
            $opened
        }

        $opened | to json --raw | save-atomic (state-dir | path join open-alerts.json)
        return
    }

    let priority = $msg.priority? | default $PRIORITY_DEFAULT | into int
    let urgency = if $priority >= $PRIORITY_CRITICAL_MIN { "critical" } else if $priority <= $PRIORITY_LOW_MAX { "low" } else { "normal" }
    let title = $msg.title? | default ($msg.topic? | default ntfy)

    notify-send ntfy $GLYPH_NTFY $urgency $title $text (https $msg.click?) | ignore
}

def last-id-read []: nothing -> string {
    let file = state-dir | path join last-id
    let written = modified $file
    if $written == null or $written < (date now) - $MAX_REPLAY { return "" }
    open --raw $file | str trim
}

# Whether ntfy sent its `open` event: curl's failure never reaches nu from a streamed `for`, so 401/403 end false.
def subscribe [sub: record, since: string, token: string]: nothing -> bool {
    let query = if $since == "" { "" } else { $"?({since: $since} | url build-query)" }
    let url = $"($sub.server)/($sub.topics | each { url encode } | str join ',')/json($query)"
    let last_id = state-dir | path join last-id
    mut lab_modified = modified (homelab-lab-path)
    mut opened = false

    # the token goes to curl on stdin: on the command line every local user could read it with ps
    # iterate the stream directly: a `let` would collect the whole response first, so nothing shows until curl exits
    for line in ($"Authorization: Bearer ($token)\n" | ^curl --silent --show-error --fail --no-buffer --speed-limit 1
        --speed-time $IDLE_S --header "User-Agent: ntfy-notify" --header @- $url | lines) {
        let msg = try { $line | from json } catch { null }
        if ($msg | describe) !~ '^record' { continue }
        $opened = true

        if $msg.event? != "message" {
            let written = modified $last_id
            if $written != null and (date now) - $written > $LAST_ID_REFRESH { touch $last_id }
            let lab_now = modified (homelab-lab-path)

            if $lab_now != $lab_modified {
                # lab.json changed: the next round starts from its topics again, refused ones included
                if (subscription (lab-ntfy).ntfy) != $sub { return true }
                $lab_modified = $lab_now
            }

            continue
        }

        if (date now) - (($msg.time? | default 0) * 1_000_000_000 | into datetime) < $MAX_REPLAY { notify $msg }

        $msg.id? | default "" | save-atomic $last_id
    }

    $opened
}

def main []: nothing -> nothing {
    mkdir (state-dir)
    mut delay_s = $BACKOFF_MIN_S
    # topics the server refused, until lab.json changes (the lab's acl and lab.json agree again after its deploy)
    mut denied: list<string> = []
    mut denied_lab: any = null
    mut reported: any = null

    loop {
        let started = date now
        let token = token-read

        if $token == "" {
            print --stderr $"ntfy-notify: no token in ($TOKEN_FILE), waiting"
            sleep $NO_TOPICS_WAIT
            continue
        }

        let lab_now = modified (homelab-lab-path)
        if $lab_now != $denied_lab { $denied = []; $denied_lab = $lab_now }
        let lab = lab-ntfy
        $reported = lab-reason-report $lab.reason $reported
        let sub = subscription $lab.ntfy $denied

        if $sub == null {
            print --stderr $"ntfy-notify: no ntfy topics the server allows \(lab.json: ($lab.reason | default 'read')\)"
            sleep $NO_TOPICS_WAIT
            continue
        }

        let failed = try { not (subscribe $sub (last-id-read) $token) } catch {|e| print --stderr $"ntfy-notify: ($e.msg)"; true }

        if $failed {
            let refused = topics-refused $sub $token
            if ($refused | is-not-empty) {
                print --stderr $"ntfy-notify: the server refuses ($refused | str join ', '), subscribing without them"
                $denied = $denied ++ $refused
            }
        }

        $delay_s = if (date now) - $started > $HEALTHY { $BACKOFF_MIN_S } else {
            [($delay_s * 2) $BACKOFF_MAX_S] | math min
        }

        sleep ($delay_s * 1sec)
    }
}
