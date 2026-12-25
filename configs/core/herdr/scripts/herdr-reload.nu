#!/usr/bin/env -S nu --no-config-file
# Reloads the running herdr server's config; a server that is not running reads the new file when it starts.

def main []: nothing -> nothing {
    let reload = do { ^herdr server reload-config } | complete
    # the result on stdout, an error on stderr
    let out = try { $reload.stdout + $reload.stderr | from json } catch { null }
    let refused = $out | get --optional error.code
    let status = $out | get --optional result.status
    if $refused != null and $status != null { error make {msg: $"herdr-reload: herdr answered ($refused) and ($status) at once"} }
    if ($out | is-empty) and $reload.exit_code == 0 { error make {msg: "herdr-reload: herdr exited 0 without an answer"} }

    if $refused == server_not_running { return }

    if $reload.exit_code != 0 or $status != applied {
        print --stderr $"herdr-reload: ($reload.stdout + $reload.stderr | str trim)"
        exit 1
    }

    # applied all the same: what herdr said about the config is worth reading, not a failure
    let diagnostics = $out | get --optional result.diagnostics | default []
    if ($diagnostics | is-not-empty) { print --stderr $"herdr-reload: ($diagnostics | to json --raw)" }
}
