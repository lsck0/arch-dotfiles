#!/usr/bin/env -S nu --no-config-file

const REPO = path self | path expand | path dirname --num-levels 5
use std/assert
use ($REPO | path join platforms homelab.nu) [HOMELAB]
use ($REPO | path join scripts lib state.nu) [xdg]

# core/nas's automount of lab.json's nas.tokens, where the lab publishes the token it rotates
const TOKEN_MOUNT = "/mnt/labtokens"
const TOKEN_NAME = "grafana-claude.token"
# any request a Viewer token may make: 200 with a valid one, 401 with a revoked or expired one
const PROBE = "/api/org"
const PROBE_TIMEOUT_S = 10

def fail [msg: string]: nothing -> nothing {
    assert ($msg !~ 'glsa_') "grafana-mcp: the message carries a token"
    print --stderr $"grafana-mcp: ($msg)"
    exit 1
}

# Refuses an empty or rejected token before mcp-grafana starts, so a dead one fails here instead of on every call.
def token-check [url: string, file: path]: nothing -> nothing {
    assert ($url | str starts-with "https://") $"grafana-mcp: the token would go unencrypted to ($url)"
    # the probe's path is appended as it is
    assert (not ($url | str ends-with "/")) $"grafana-mcp: ($url) ends in a slash, every probe would miss"
    let token = try { open --raw $file | decode utf-8 | str trim } catch { "" }
    if $token == "" { fail $"($file) is missing or empty: is ($HOMELAB.nas.tokens) mounted \(mnt-labtokens.automount\)?" }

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

def --wrapped main [...args]: nothing -> nothing {
    let url = $HOMELAB.monitoring.grafana
    let file = $TOKEN_MOUNT | path join $TOKEN_NAME
    assert ($PROBE_TIMEOUT_S > 0) "grafana-mcp: curl reads a timeout of 0 as none"
    assert ($HOMELAB.nas.tokens | is-not-empty) "grafana-mcp: the lab shares no tokens, dot registers this server only where it does"
    assert ($file | path basename | str starts-with grafana-) $"grafana-mcp: ($file) is another service's token"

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
