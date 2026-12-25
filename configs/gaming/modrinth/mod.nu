use module.nu *
use std/assert

# links into ~/sync depend on what syncthing and the launcher created since, not on any input
export const meta = {packages: {pacman: [modrinth-app sqlite]}, backup: {secrets: true}, volatile: true}

const LOGIN_TABLES = [minecraft_users modrinth_users minecraft_device_tokens]

def paths []: nothing -> record {
    let data = xdg data ModrinthApp
    let saved = secret-path keys modrinth

    let all = {
        data: $data, db: ($data | path join app.db), seed: (host-seed $saved app.db), saved: (host-file $saved app.db)
        saves: ($nu.home-dir | path join sync games mc saves)
    }

    assert ($all.saves | str contains "/sync/") $"paths: ($all.saves) is outside ~/sync"
    assert ($all.saved != $all.db) $"paths: ($all.db) is its own backup"
    $all
}

# a profile whose synced saves dir syncthing already delivered: dot only links to it, never creates or fills it
def unlinked [p: record]: nothing -> list<path> {
    assert ($p.saves != $p.data) $"unlinked: ($p.saves) would link to itself"
    let profiles = glob ($p.data | path join profiles *) --no-file | where {|profile|
        let live = $profile | path join saves
        ($live | path type) != symlink and ($p.saves | path join ($profile | path basename) | path exists)
    }

    assert ($profiles | all { ($in | path dirname) == ($p.data | path join profiles) }) $"unlinked: ($profiles) leaves the profiles dir"
    $profiles
}

# The launcher, or a Minecraft it started: that java runs from and on the launcher's data dir, any other java does not.
def modrinth-running [data: path]: nothing -> bool {
    assert ($data | path basename | str length | $in > 3) $"modrinth-running: ($data) would match any java"
    assert ($data | str starts-with "/") $"modrinth-running: ($data) is not absolute, no command line holds it"
    (process-running modrinth-app) or (ps --long | any {|p| $p.name == java and ($p.command | str contains $data) })
}

export def link [cfg: record] {
    assert equal ($LOGIN_TABLES | uniq) $LOGIN_TABLES "link: a login table is listed twice"
    if not (command-exists modrinth-app) { return [] }
    let p = paths
    let busy = modrinth-running $p.data
    let relocate = (profile-has secrets) and (platform-has homelab) and ($p.saves | path exists) and not $busy and (unlinked $p | is-not-empty)

    let decls = [
        # seeded once: modrinth rewrites app.db in place
        (if (secret-is-plaintext $p.seed) { step seed --creates $p.db })
        (step relocate --done=(not $relocate))
    ]

    let seeds = $decls | compact | where target == seed
    assert ($seeds | all { $in.creates == $p.db }) "link: a seed without app.db as its output would run over modrinth's own"
    $decls
}

export def seed []: nothing -> nothing {
    let p = paths
    assert (secret-is-plaintext $p.seed) $"seed: ($p.seed) is locked"
    assert ($p.seed != $p.db) $"seed: ($p.db) from itself"
    mkdir $p.data
    ^cp -n $p.seed $p.db
    secret-seed-mark $p.data
}

export def relocate []: nothing -> nothing {
    let p = paths
    assert (not ($p.saves | str starts-with $"($p.data)/")) $"relocate: ($p.saves) would go with the dir the link replaces"
    for profile in (unlinked $p) {
        sync-link ($profile | path join saves) ($p.saves | path join ($profile | path basename)) modrinth
    }
}

# Login tables only (the rest churn every start); immutable on the saved copy: a plain open leaves -shm and -wal files.
def logins [db: string]: nothing -> record {
    assert ($db | str starts-with "file:/") $"logins: ($db) is no uri, sqlite would create a file of that name"
    assert ($db =~ '\?(mode=ro|immutable=1)$') $"logins: ($db) would leave -shm and -wal files"
    assert ($LOGIN_TABLES | all { $in =~ '^\w+$' }) $"logins: ($LOGIN_TABLES) is no list of table names"
    ^sqlite3 $db ...($LOGIN_TABLES | each { $"select * from ($in) order by 1" }) | complete | select exit_code stdout
}

export def backup [cfg: record]: nothing -> nothing {
    assert ($LOGIN_TABLES | is-not-empty) "backup: two empty answers are equal, no login would ever be saved"
    let p = paths
    if not (command-exists modrinth-app) or not ($p.db | path exists) { return }
    secret-seed-guard $p.data $p.seed
    let live = logins $"file:($p.db)?mode=ro"
    if $live.exit_code == 0 and $live == (logins $"file:($p.saved)?immutable=1") { return }
    sqlite-snapshot $p.db $p.saved
    assert ($p.saved | path exists) $"backup: no ($p.saved)"
}
