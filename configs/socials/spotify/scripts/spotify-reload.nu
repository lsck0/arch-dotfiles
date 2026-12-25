#!/usr/bin/env -S nu --no-config-file
# a running spotify takes a new theme or patch over its devtools socket, which its desktop entry opens on loopback once
# the port's guard is loaded

use std/assert
use hook/spicetify-apply.nu [applied]

export const DEVTOOLS_PORT = 9233
const PAGE = '^https://xpui\.app\.spotify\.com/'
const CSS_RELOAD = "document.querySelectorAll('link.userCSS').forEach(l => l.href = l.href.split('?')[0] + '?' + Date.now())"
const PAGE_RELOAD = "location.reload()"

def devtools-eval [expression: string]: nothing -> nothing {
    # no socket is a spotify that is closed, which picks the change up on its next start
    let pages = try { http get --max-time 1sec $"http://127.0.0.1:($DEVTOOLS_PORT)/json/list" } catch { return }
    let page = $pages | where type == page and url =~ $PAGE | get --optional 0

    if $page == null { return }
    let url = $page.webSocketDebuggerUrl
    let request = {id: 1, method: Runtime.evaluate, params: {expression: $expression}} | to json --raw
    assert ($request | str contains $expression) $"spotify-reload: ($expression) does not survive json, the page runs another one"
    assert (($request | lines | length) == 1) $"spotify-reload: websocat sends one line per message: ($request)"

    # whoever holds the port names the url: only one on the port is followed
    if not ($url | str starts-with $"ws://127.0.0.1:($DEVTOOLS_PORT)/") {
        error make {msg: $"spotify-reload: the debugger url ($url) is not on 127.0.0.1:($DEVTOOLS_PORT)"}
    }

    $request
    | ^websocat --one-message --no-close $url | complete
    | if $in.exit_code != 0 { print --stderr $"spotify-reload: devtools eval failed: ($in.stderr | str trim)" }
}

# Recolours a running spotify in place; --page reloads it, for a patch whose js only a reload runs.
def main [--page]: nothing -> nothing {
    assert ($CSS_RELOAD != $PAGE_RELOAD) "spotify-reload: a new theme would reload the page and stop the song"
    if $page {
        devtools-eval $PAGE_RELOAD
        return
    }

    # a copy spicetify never patched (spotify not logged in yet) has nothing to refresh
    if (which spicetify | is-empty) or not (applied) { return }
    # no -q: spicetify prints its errors to stdout, which quiet drops
    let refreshed = do { ^spicetify -n refresh } | complete
    if $refreshed.exit_code != 0 {
        let output = $"($refreshed.stdout)($refreshed.stderr)" | ansi strip | str trim
        print --stderr $"spotify-reload: spicetify refresh failed: ($output)"
        return
    }
    devtools-eval $CSS_RELOAD
}
