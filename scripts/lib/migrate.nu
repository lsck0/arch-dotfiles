# Migrations run once per machine and layer; `export const layer = "system"` makes one root's.

use std/assert
use log.nu *
use state.nu [LIB_DIR nu-bin]
use ledger.nu [ledger-get ledger-set]

const MIGRATION_FILE = '^(\d{4})-[a-z0-9-]+\.nu$'
const SYSTEM_LAYER = 'export const layer = "system"'

def migrations-list [repo: path]: nothing -> table<id: string, file: path, layer: string> {
    let dir = $repo | path join migrations
    if not ($dir | path exists) { return [] }

    let found = ls $dir | where ($it.name | path basename) =~ $MIGRATION_FILE | sort-by name | each {|f|
        let text = open --raw $f.name
        assert ($text !~ '\bconst layer\b' or ($text | str contains $SYSTEM_LAYER)) $"($f.name): a layer spelled so that it runs as the user's"

        {
            id: ($f.name | path basename | str replace ".nu" "")
            file: $f.name
            layer: (if ($text | str contains $SYSTEM_LAYER) { "system" } else { "user" })
        }
    }

    let numbers = $found.id | each { split row "-" | first }
    assert equal $numbers ($numbers | uniq) $"migrations: two share a number under ($dir)"
    $found
}

export def migrations-pending [repo: path, layer: string]: nothing -> table {
    assert ($layer in [user system]) $"migrations-pending: no layer '($layer)'"
    let applied = ledger-get migration
    migrations-list $repo | where layer == $layer and id not-in $applied
}

def migration-run [m: record]: nothing -> nothing {
    assert ($m.id not-in (ledger-get migration)) $"migration ($m.id) ran before"
    assert ($m.file | path exists) $"migration ($m.id): no ($m.file)"
    log-info $"migration ($m.id)" {kind: migration, target: $m.id}
    ^(nu-bin) --no-config-file -I $LIB_DIR -c $"use ($m.file | to nuon) [up]; up"
    ledger-set migration (ledger-get migration | append $m.id)
    assert ($m.id in (ledger-get migration)) $"migration ($m.id) ran and is not recorded, the next run would repeat it"
}

# Whether no migration run has marked this layer yet, as on a login that never synced.
export def migrations-fresh [layer: string]: nothing -> bool { $layer not-in (ledger-get initialised) }

# A layer's first run baselines every migration; its initialised marker keeps it from looking fresh later.
export def migrations-run [repo: path, layer: string, --baseline]: nothing -> list<string> {
    assert ($layer in [user system]) $"migrations-run: no layer '($layer)'"
    let pending = migrations-pending $repo $layer
    let fresh = migrations-fresh $layer

    if $baseline or $fresh {
        ledger-set migration (ledger-get migration | append $pending.id)
        # last: a run killed before it baselines again, one killed after an earlier mark would run every migration
        if $fresh { ledger-set initialised (ledger-get initialised | append $layer) }
        assert not (migrations-fresh $layer) $"migrations-run: the ($layer) layer still looks fresh"
        assert (migrations-pending $repo $layer | is-empty) "migrations-run: the baseline left a migration to run"
        return $pending.id
    }

    for m in $pending { migration-run $m }

    assert (migrations-pending $repo $layer | is-empty) "migrations-run: a migration is still pending after its run"
    $pending.id
}
