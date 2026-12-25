# Proton sign-ins across a reinstall: per app a tar of session files and Secret Service items, never over a live one.

use ../../../../../scripts/lib/secrets.nu [secret-is-plaintext]
use ../../../../../scripts/lib/state.nu [sqlite-snapshot xdg tmp-dir-run]
use std/assert

# files: under the app's state dir; items: the Secret Service search that finds its items
export const APPS = [
    {name: pass, dir: [config "Proton Pass"], files: ["Partitions/app/Cookies" "Partitions/app/Local Storage"], items: null}
    {name: mail, dir: [config "Proton Mail"], files: ["Partitions/app/Cookies" "Partitions/app/Local Storage"], items: null}
    {name: meet, dir: [config "Proton Meet"], files: [Cookies "Local Storage"], items: null}
    {
        name: authenticator, dir: [data me.proton.authenticator]
        files: [cookies databases localstorage mediakeys preferences.dat storage]
        items: {service: com.proton.authenticator}
    }
    {name: vpn, dir: null, files: [], items: {service: Proton}}
]
export const MARKER = "proton-sessions/restored"
# a backup of an app with nothing live: its archive stays as it was
export const NOT_SIGNED_IN = "not signed in, kept"

const BUS = "org.freedesktop.secrets"
const SERVICE_PATH = "/org/freedesktop/secrets"
const SERVICE_IFACE = "org.freedesktop.Secret.Service"
const NO_OBJECT = "/"
const ITEMS_HELPER = path self keyring-items.py
const ITEMS_FILE = "items.json"
const FILES_DIR = "files"
const SQLITE_MAGIC = 0x[53 51 4c 69 74 65 20 66 6f 72 6d 61 74 20 33 00]
# rebuilt by the app at start, or a moving part of a live database that .backup folds in
const SKIPPED_NAMES = [LOCK LOG LOG.old]
const SKIPPED_SUFFIXES = [-wal -shm -journal]

def busctl-json [...args: string]: nothing -> any {
    # systemd would start the service a call names, and a keyring made outside a login has another password
    assert ("--auto-start=yes" not-in $args) "busctl-json: a call that may start the keyring"
    ^busctl --user --json=short ...$args | from json | get data
}

def app-dir [app: record]: nothing -> any {
    assert ($app.dir == null or ($app.dir | length) == 2) $"sessions: ($app.name)'s dir is an xdg kind and a name"
    assert ($app.dir != null or ($app.files | is-empty)) $"sessions: ($app.name) lists files without a dir"
    if $app.dir == null { null } else { xdg $app.dir.0 $app.dir.1 }
}

# A running, unlocked Secret Service; never starts one: outside a login that makes a keyring the password cannot open.
def keyring-ready []: nothing -> bool {
    let owned = try {
        busctl-json call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus NameHasOwner s $BUS | first
    } catch { false }

    if not $owned { return false }
    let collection = busctl-json call $BUS $SERVICE_PATH $SERVICE_IFACE ReadAlias s default | first
    assert ($SERVICE_PATH == $"/($BUS | str replace --all '.' '/')") "sessions: the path of another service"
    if $collection == $NO_OBJECT { return false }
    assert ($collection | str starts-with $"($SERVICE_PATH)/") $"sessions: ($collection) is no collection"
    not (busctl-json get-property $BUS $collection org.freedesktop.Secret.Collection Locked)
}

# Whether an item matches attributes, unlocked or locked (SearchItems answers both lists).
def keyring-items-exist [attributes: record]: nothing -> bool {
    # an empty search answers every item of the keyring
    assert ($attributes | is-not-empty) "sessions: a search without attributes finds any app's items"
    let count = $attributes | columns | length | into string
    let args = $attributes | items {|key, value| [$key $value] } | flatten
    assert equal ($args | length) (2 * ($count | into int)) "sessions: busctl reads the attributes as pairs"
    busctl-json call $BUS $SERVICE_PATH $SERVICE_IFACE SearchItems "a{ss}" $count ...$args | flatten | is-not-empty
}

# Copies a file or tree, each SQLite database through .backup so a live one arrives whole.
def tree-copy [src: path, dest: path]: nothing -> nothing {
    assert not ($dest | str starts-with $"($src)/") $"sessions: ($dest) lies inside ($src), the copy would hold itself"
    assert (($SQLITE_MAGIC | bytes length) == 16) "sessions: sqlite's header is 16 bytes, a shorter one matches other files"
    let files = if ($src | path type) == file { [""] } else {
        ^find $src -type f -printf '%P\n' | lines
    }
    let skipped = {|name|
        let base = $name | path basename
        $base in $SKIPPED_NAMES or ($SKIPPED_SUFFIXES | any {|suffix| $base | str ends-with $suffix })
    }
    for file in ($files | where {|f| not (do $skipped $f) }) {
        let from = if $file == "" { $src } else { $src | path join $file }
        assert ($from | str starts-with $src) $"sessions: ($from) lies outside ($src)"
        let to = if $file == "" { $dest } else { $dest | path join $file }

        mkdir ($to | path dirname)
        let head = open --raw $from | first ($SQLITE_MAGIC | bytes length) | into binary

        if $head == $SQLITE_MAGIC {
            sqlite-snapshot $from $to
            ^chmod $"--reference=($from)" $to
        } else {
            ^cp --preserve=mode $from $to
        }
    }
}

# Runs body on a fresh private dir in the runtime dir, removed afterwards even when body fails: it holds session copies.
def stage-with [body: closure]: nothing -> any {
    let mode = ls --long --directory (xdg runtime) | get 0.mode
    if $mode != "rwx------" { error make {msg: $"sessions: (xdg runtime) is ($mode), session copies would lie open"} }
    tmp-dir-run --parent (xdg runtime) $body
}

# Whether any part of the app's session is on this machine: one of its files or one of its items.
def session-live [app: record]: nothing -> bool {
    assert ($app.items != null or ($app.files | is-not-empty)) $"sessions: nothing tells whether ($app.name) is signed in"
    let dir = app-dir $app
    let file_live = $dir != null and ($app.files | any {|f| $dir | path join $f | path exists })
    $file_live or ($app.items != null and (keyring-items-exist $app.items))
}

# Writes the app's session into archive, byte-stable when unchanged; false when nothing of it is live.
export def session-backup [app: record, archive: path]: nothing -> bool {
    assert (($archive | path parse).stem == $app.name) $"sessions: ($app.name)'s session would land in ($archive)"
    assert (($archive | path parse).extension == tar) $"sessions: ($archive) is no tar"
    let dir = app-dir $app
    let files = if $dir == null { [] } else { $app.files | where {|f| $dir | path join $f | path exists } }
    let items = if $app.items == null { [] } else { ^/usr/bin/python3 -I $ITEMS_HELPER load ($app.items | to json --raw) | from json }

    if ($files | is-empty) and ($items | is-empty) { return false }
    let built = $"($archive).new"
    assert ($files | all { not ($in | str starts-with "/") }) $"sessions: ($app.name) lists a file outside its dir"
    mkdir ($archive | path dirname)

    stage-with {|stage|
        for file in $files { tree-copy ($dir | path join $file) ($stage | path join $FILES_DIR $file) }
        if ($items | is-not-empty) { $items | to json | save ($stage | path join $ITEMS_FILE) }
        ^tar --create --file $built --directory $stage --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --format=gnu .
        ^chmod 600 $built
    }
    let same = ($archive | path exists) and ((open --raw $archive | hash sha256) == (open --raw $built | hash sha256))

    if $same { ^rm -f $built } else { ^mv -f $built $archive }
    assert ($archive | path exists) $"sessions: ($app.name) was saved without an archive"
    assert not ($built | path exists) $"sessions: ($built) stays beside the archive"
    true
}

# Restores one app from archive: none, locked (git-crypt), waiting (keyring locked), live (kept) or restored.
export def session-restore [app: record, archive: path]: nothing -> string {
    if not ($archive | path exists) { return none }
    assert (($archive | path parse).stem == $app.name) $"sessions: ($archive) is not ($app.name)'s session"
    if not (secret-is-plaintext $archive) { return locked }
    if $app.items != null and not (keyring-ready) { return waiting }
    if (session-live $app) { return live }
    assert ($app.items == null or ($app.items | is-not-empty)) $"sessions: ($app.name)'s items have no attributes to be found by"

    stage-with {|stage|
        ^tar --extract --file $archive --directory $stage --no-same-owner
        let items = $stage | path join $ITEMS_FILE
        if ($items | path exists) { open --raw $items | ^/usr/bin/python3 -I $ITEMS_HELPER save }
        let files = $stage | path join $FILES_DIR
        assert (($items | path exists) or ($files | path exists)) $"sessions: ($archive) holds neither files nor items"
        let dir = app-dir $app

        if $dir != null and ($files | path exists) {
            mkdir $dir
            ^cp --recursive --no-clobber --preserve=mode $"($files)/." $dir
            # cp carries the stage dir's mode onto dir
            ^chmod 700 $dir
        }
    }
    "restored"
}

# This machine's archives in the repo's secrets, one <app>.tar each.
export def sessions-archives [repo: path]: nothing -> path {
    assert ($repo | str starts-with "/") $"sessions: ($repo) depends on where the restore runs"
    let archives = $repo | path join configs secrets keys proton (sys host | get hostname)
    assert (($archives | path relative-to $repo) | str starts-with configs/secrets/keys/) $"sessions: ($archives) is not encrypted"
    $archives
}

export def sessions-restore [archives: path]: nothing -> table {
    let statuses = $APPS | each {|app| {app: $app.name, status: (session-restore $app ($archives | path join $"($app.name).tar"))} }
    assert equal ($APPS.name | uniq --repeated) [] "sessions: two apps share an archive"
    assert ($statuses | all { $in.status in [none locked waiting live restored] }) "sessions: a status sessions-settle does not know"
    $statuses
}

export def sessions-backup [archives: path]: nothing -> table {
    let statuses = $APPS | each {|app|
        if $app.items != null and not (keyring-ready) {
            return {app: $app.name, status: "keyring locked, kept"}
        }

        let saved = session-backup $app ($archives | path join $"($app.name).tar")
        {app: $app.name, status: (if $saved { "saved" } else { $NOT_SIGNED_IN })}
    }
    assert equal ($statuses | length) ($APPS | length) "sessions: an app without a status"
    $statuses
}

# Marks the restore done once every app is restored, live or without archive; locked or waiting keeps the unit armed.
export def sessions-settle [statuses: table]: nothing -> nothing {
    assert ($statuses | is-not-empty) "sessions: a restore of nothing would be marked done"
    if ($statuses | any {|s| $s.status in [locked waiting] }) { return }
    mkdir (xdg state $MARKER | path dirname)
    touch (xdg state $MARKER)
    assert (xdg state $MARKER | path exists) "sessions: the restore would run again at every login"
}
