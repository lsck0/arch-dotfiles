#!/usr/bin/env -S nu --no-config-file

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join platforms homelab.nu) [HOMELAB]
use ($REPO | path join scripts lib secrets.nu) [secret-is-plaintext]
use ($REPO | path join scripts lib state.nu) [xdg]

# core/nas's automount of lab.json's nas.tokens, where the lab publishes the token it rotates
const TOKEN_MOUNT = "/mnt/labtokens"
const TOKEN_NAME = "grafana-claude.token"
# the hand-placed copy, until lab.json names nas.tokens
const TOKEN_COPY = $REPO | path join configs secrets keys grafana-mcp-token
# any request a Viewer token may make: 200 with a valid one, 401 with a revoked or expired one
const PROBE = "/api/org"
const PROBE_TIMEOUT_S = 10

def fail [msg: string]: nothing -> nothing {
    print --stderr $"grafana-mcp: ($msg)"
    exit 1
}

def token-file []: nothing -> path {
    if $HOMELAB.nas.tokens? != null { return ($TOKEN_MOUNT | path join $TOKEN_NAME) }
    if not (secret-is-plaintext $TOKEN_COPY) { fail $"($TOKEN_COPY) is missing or locked: dot secrets unlock" }
    $TOKEN_COPY
}

# Refuses an empty or rejected token before mcp-grafana starts, so a dead one fails here instead of on every call.
def token-check [url: string, file: path]: nothing -> nothing {
    let token = try { open --raw $file | decode utf-8 | str trim } catch {|e| "" }
    if $token == "" { fail $"($file) is missing or empty \(($HOMELAB.nas.tokens? | default 'no nas.tokens')\)" }
    # the token goes to curl on stdin: on the command line every local user could read it with ps
    let code = (
        $"Authorization: Bearer ($token)\n" | ^curl --silent --output /dev/null --write-out "%{http_code}"
            --max-time $PROBE_TIMEOUT_S --header @- $"($url)($PROBE)" | complete | get stdout | str trim
    )
    match $code {
        "200" => {}
        "401" | "403" => { fail $"($url) rejects the token in ($file) \(HTTP ($code)\): the lab rotated or revoked it, ask homelab-*" }
        _ => { fail $"($url)($PROBE) answered HTTP ($code), not 200: grafana is unreachable or down" }
    }
}

def --wrapped main [...args: string]: nothing -> nothing {
    let url = $HOMELAB.monitoring.grafana
    let file = token-file
    token-check $url $file
    load-env {
        GRAFANA_URL: $url
        GRAFANA_SERVICE_ACCOUNT_TOKEN_FILE: $file
        GRAFANA_USAGE_STATS: disabled
        DO_NOT_TRACK: "1"
    }
    (exec (xdg data mcp-grafana mcp-grafana) -t stdio --usage-stats disabled
        --disable-write --disable-admin --disable-docs ...$args)
}
