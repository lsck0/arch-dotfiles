#!/usr/bin/env -S nu --no-config-file
# the server takes no socket path for a host: scram over 127.0.0.1 with a per-machine password in PGPASSFILE

const REPO = path self | path expand | path dirname --num-levels 5
use std/assert
use ($REPO | path join scripts lib state.nu) [xdg]

const HOST = "127.0.0.1"
const PORT = 5432
const SOCKET = "/run/postgresql"
const PASSWORD_BYTES = 24

def login-works [host: string]: nothing -> bool {
    assert ($host in [$HOST $SOCKET]) $"postgres-mcp: the login is tried on another machine, ($host)"
    (with-env {PGHOST: $host} { ^psql -XqtAw -c 'SELECT 1' | complete }).exit_code == 0
}

def main []: nothing -> nothing {
    let pgpass = $env.PGPASSFILE? | default (xdg data pgpass)
    let prefix = $"($HOST):($PORT):*:($env.USER):"
    assert ($HOST | str starts-with "127.") $"postgres-mcp: PGSSLMODE is off, ($HOST) would see the password"
    assert equal ($prefix | split row ":" | length) 5 $"postgres-mcp: libpq reads ($prefix) as other fields"
    assert ($PASSWORD_BYTES >= 16) $"postgres-mcp: ($PASSWORD_BYTES) bytes of password can be guessed"

    load-env {
        PGHOST: $HOST, PGPORT: ($PORT | into string), PGUSER: $env.USER, PGDATABASE: $env.USER, PGSSLMODE: disable
        PGPASSFILE: $pgpass
    }

    # 0600 before a password lands in it
    if not ($pgpass | path exists) { touch $pgpass }
    ^chmod 600 $pgpass

    if not (open --raw $pgpass | lines | any { str starts-with $prefix }) {
        $"($prefix)(^openssl rand -hex $PASSWORD_BYTES)\n" | save --append $pgpass
    }

    # a fresh role or PGPASSFILE is out of step: set it over the socket, through stdin so it stays out of ps
    if not (login-works $HOST) and (login-works $SOCKET) {
        let password = open --raw $pgpass | lines | where { str starts-with $prefix } | first
            | str substring ($prefix | str length)..
        let sql = $"ALTER ROLE CURRENT_USER PASSWORD '($password)';"
        with-env {PGHOST: $SOCKET} { $sql | ^psql -Xqw -v ON_ERROR_STOP=1 | ignore }
    }

    let servers = glob (xdg data pgedge-postgres-mcp * pgedge-postgres-mcp)
        | sort-by {|p| $p | path dirname | path basename | split row . | each { into int } }

    if ($servers | is-empty) { print --stderr "postgres-mcp: no server installed, run dot apply"; exit 1 }

    exec ($servers | last) -config /dev/null
}
