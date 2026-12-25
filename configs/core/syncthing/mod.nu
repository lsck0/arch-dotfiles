use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]
use scripts/pairing.nu [pairing-read]
use proc.nu [succeeds wait-until]
use std/assert

export const meta = {
    backup: {secrets: true}
    inputs: [~/.local/state/syncthing/cert.pem ~/.local/state/syncthing/key.pem ~/sync/.stignore]
    owner_packages: {pacman: [syncthing]}
}

export const options = {
    nas_address: {
        type: string?
        default: $HOMELAB.nas.syncthing
        doc: "Address of the homelab NAS device (the lab's nas role); discovery is off, so this is how it is found"
        label: "NAS address"
    }
    versions_max_age_days: {
        type: int
        default: 30
        doc: "Days staggered versioning keeps old versions of files in ~/sync"
        label: "Version retention (days)"
        min: 1
    }
}

const IDENTITY = [[file mode]; [config.xml 600] [cert.pem 644] [key.pem 600]]
const API_WAIT = 30sec
const API_POLL = 1sec
const GUI_TRIES = 3
const PASSWORD_SHAPE = '^[A-Za-z0-9+/=._~-]+$'
# third-party archives (engine zips, launchers) live on the NAS's bulk/vendor, outside syncthing
const STIGNORE_LINES = ["**/.identity" "/vendor"]
const DAY_S = 24 * 60 * 60
const NAS_NAME = '(^|-)nas$'
# upstream's default; the stored configs carry 20
const RECONNECT_INTERVAL_S = 60
# the gui's own login form: 2xx only for the stored user and password, 403 otherwise
const GUI_LOGIN_PATH = "rest/noauth/auth/password"
const GUI_LOGIN_OK = 200..299
const GUI_LOGIN_TIMEOUT = 5sec

def secret-dir []: nothing -> path {
    let dir = secret-path keys syncthing (sys host | get hostname)
    assert ($dir | str contains /configs/secrets/keys/) $"syncthing: ($dir) is not encrypted, key.pem would be public"
    # two machines on one identity knock each other off the network
    assert (($dir | path basename) != syncthing) "syncthing: every machine would share one identity"
    $dir
}

def gui-secret []: nothing -> path {
    let file = secret-path keys syncthing gui-password
    assert (($file | path basename) not-in $IDENTITY.file) $"syncthing: ($file) is part of the identity"
    $file
}

def --wrapped st [...args]: nothing -> string {
    # argv is any local user's to read: gui-login sends the password on stdin
    assert ("password" not-in $args) "st: a password on the command line"
    ^syncthing cli ...$args | str trim
}

def api-wait []: nothing -> nothing {
    assert ($API_POLL < $API_WAIT) "syncthing: the api would be asked once"
    if not (wait-until $API_WAIT $API_POLL { succeeds syncthing cli show system }) {
        error make {msg: $"syncthing: the api did not answer in ($API_WAIT), settings not applied"}
    }
}

def stignore-file []: nothing -> path {
    assert ($STIGNORE_LINES | all { ($in | str trim) == $in }) "syncthing: a line that never equals the one read back"
    $nu.home-dir | path join sync .stignore
}

def stignore-lines []: nothing -> list<string> {
    if (stignore-file | path exists) { open --raw (stignore-file) | lines } else { [] }
}

# The lab names a device by its hostname's last word: luca-pc is pc.
def lab-device []: nothing -> string {
    let device = sys host | get hostname | split row "-" | last
    assert ($device != "") "syncthing: a hostname ending in a dash names no device of the lab"
    $device
}

# This machine's backup folders on the NAS, each the home dir its path ends in: devices/pc/documents is ~/documents.
def backup-folders []: nothing -> list<record> {
    let folders = $HOMELAB.nas.syncthing_folders | where device == (lab-device) | each {|f|
        {id: $f.id, path: ($nu.home-dir | path join ($f.path | path basename))}
    }
    assert equal ($folders.path? | default [] | uniq --repeated) [] "syncthing: one directory in two backup folders"
    assert ($folders | all { $in.path != $nu.home-dir }) "syncthing: a backup folder over the whole home"
    # its versions would be backed up beside the folder syncthing already carries
    assert ($folders | all { ($in.path | path basename) != sync }) "syncthing: ~/sync is a folder of its own"
    $folders
}

# Adds the lines to ~/sync/.stignore, keeping edits: the one file in ~/sync the dotfiles touch (it never syncs).
export def stignore []: nothing -> nothing {
    let lines = stignore-lines
    let missing = $STIGNORE_LINES | where $it not-in $lines
    if ($missing | is-empty) { return }
    let wanted = $lines | append $missing
    assert ($STIGNORE_LINES | all { $in in $wanted }) "stignore: a line is still missing"
    assert equal ($wanted | first ($lines | length)) $lines "stignore: an edit of the live file got lost"
    $wanted | to text | save --force (stignore-file)
}

# Installs the device identity before the daemon starts, so it comes up paired.
export def identity-install []: nothing -> nothing {
    let state = xdg state syncthing
    # before the daemon stops: a locked blob in place of the key would make it start as a new device
    assert ($IDENTITY.file | all {|f| secret-is-plaintext (secret-dir | path join $f) }) $"syncthing: (secret-dir) is locked or incomplete"
    assert (($IDENTITY | where file == key.pem | get 0.mode) == 600) "syncthing: every local user could read key.pem"
    ^systemctl --user stop syncthing.service
    for f in $IDENTITY { ^install -D -m $f.mode (secret-dir | path join $f.file) ($state | path join $f.file) }

    # unit-enable --now starts only a unit it enables; an enabled one comes back up here, on the new identity
    if (^systemctl --user is-enabled syncthing.service | complete | get stdout | str trim) == "enabled" {
        ^systemctl --user start syncthing.service
    }
}

# The file the gui password comes from: the secret when readable, else one generated on this machine.
def gui-password-file []: nothing -> path {
    let secret = gui-secret
    if (secret-is-plaintext $secret) { $secret } else { xdg state syncthing gui-password }
}

# A hash of the password api-config sets: a rotated secret or a regenerated password differs, an unlock alone does not.
def gui-version []: nothing -> string {
    let file = gui-password-file
    if not ($file | path exists) { return "" }
    open --raw $file | str trim | hash sha256
}

def gui-password []: nothing -> string {
    let file = gui-password-file

    if $file != (gui-secret) and (not ($file | path exists) or (open --raw $file | str trim | is-empty)) {
        ^bash -c 'umask 077 && head -c 24 /dev/urandom | base64 > "$1"' gui $file
        assert ((ls --long $file | get 0.mode) == "rw-------") $"syncthing: every local user could read ($file)"
        assert ((open --raw $file | str trim) =~ $PASSWORD_SHAPE) $"syncthing: the password generated into ($file) would be refused"
        log-warn $"syncthing: no (gui-secret), generated the gui password into ($file)"
    }

    open --raw $file | str trim
}

# Logs in through the gui: a stored hash alone does not show that a rotated password reached it.
def gui-login-accepted [user: string, password: string]: nothing -> bool {
    assert (403 not-in $GUI_LOGIN_OK) "syncthing: a refused login would count as one"
    let url = $"http://(st config gui raw-address get)/($GUI_LOGIN_PATH)"
    let login = {username: $user, password: $password}

    let response = try {
        http post --full --allow-errors --max-time $GUI_LOGIN_TIMEOUT --content-type application/json $url $login
    } catch { null }

    $response != null and $response.status in $GUI_LOGIN_OK
}

# Locks the gui, from which any local login could read the api key; the password goes over stdin.
def gui-login [user: string, password: string]: nothing -> nothing {
    assert ($user != "") "syncthing: a gui without a user has no login"
    assert ($GUI_TRIES > 0) "syncthing: the login would never be set"
    # base64's alphabet is what gui-password generates
    assert ("aZ09+/=" =~ $PASSWORD_SHAPE) "syncthing: a password generated here would be refused"
    assert not ("a b" =~ $PASSWORD_SHAPE) "syncthing: a blank would end the password in the cli's line"
    if $password !~ $PASSWORD_SHAPE { error make {msg: "syncthing: the gui password may only hold base64 characters"} }
    # one call per setting, read back: a gui change restarts the listener and `cli -` silently loses the next line
    let set = seq 1 $GUI_TRIES | any {|_|
        try { st config gui user set $user }
        api-wait
        try { $"config gui password set ($password)\n" | ^syncthing cli - o+e>| ignore }
        api-wait
        sleep 1sec
        api-wait
        gui-login-accepted $user $password
    }
    if not $set { error make {msg: "syncthing: the gui login did not stick, the gui is open to every local user"} }
}

export def api-config [paired: string, versions_max_age_s: string, nas: string = "", backups: string = "[]"]: nothing -> nothing {
    assert ($paired in ["true" "false"]) $"api-config: paired is ($paired)"
    assert ($versions_max_age_s =~ '^[1-9]\d*$') $"api-config: maxAge ($versions_max_age_s) would keep no version, or every one"
    assert ($RECONNECT_INTERVAL_S > 0) "api-config: syncthing would never look for the NAS again"
    let wanted = $backups | from nuon
    assert ("sync" not-in $wanted.id?) "api-config: a send-only backup in place of the sync folder"
    assert equal ($wanted.id? | default [] | uniq --repeated) [] "api-config: two backup folders share an id"
    api-wait

    if $nas != "" {
        for id in (st config devices list | lines) {
            if (st config devices $id name get) =~ $NAS_NAME and (try { st config devices $id addresses 0 get } catch { "" }) != $nas {
                st config devices $id addresses 0 set $nas
            }
        }
    }

    for option in [local-ann-enabled global-ann-enabled relays-enabled natenabled crenabled] {
        st config options $option set false
    }

    st config options reconnect-intervals set ($RECONNECT_INTERVAL_S | into string)
    st config options uraccepted set -- -1
    gui-login (^id -un | str trim) (gui-password)
    let sync = $nu.home-dir | path join sync

    if $paired != "true" and "sync" not-in (st config folders list | lines) {
        let folder = {id: sync, label: sync, path: $sync, type: sendreceive, fsWatcherEnabled: true, ignorePerms: true}
        st config folders add-json ($folder | to json --raw)
    }

    # send-only: the NAS keeps them receive-only, so nothing there ever writes back into this home
    let nas_id = st config devices list | lines | where {|id| (st config devices $id name get) =~ $NAS_NAME } | get 0?
    let folders = st config folders list | lines
    for f in $wanted {
        if $nas_id == null { error make {msg: $"syncthing: no NAS device paired, backup folder ($f.id) not added"} }
        if $f.id in $folders { continue }
        let folder = {
            id: $f.id, label: $f.id, path: $f.path, type: sendonly
            fsWatcherEnabled: true, ignorePerms: true, devices: [{deviceID: $nas_id}]
        }
        st config folders add-json ($folder | to json --raw)
    }

    if "sync" in (st config folders list | lines) {
        st config folders sync versioning type set staggered
        st config folders sync versioning params set maxAge $versions_max_age_s

        if (st config folders sync versioning type get) != "staggered" {
            error make {msg: "syncthing: staggered versioning on sync did not stick"}
        }
    }
}

export def link [cfg: record] {
    if not (owner-unlocked) or not (platform-has homelab) { return [] }
    # discovery and relays are off: a bare host name or udp address leaves the NAS unfound
    assert ($HOMELAB.nas.syncthing | str starts-with "tcp://") $"syncthing: ($HOMELAB.nas.syncthing) is no address syncthing dials"
    assert ("**/.identity" in $STIGNORE_LINES) "syncthing: a repo's credentials would reach every device"
    assert ("homelab-nas" =~ $NAS_NAME) "syncthing: the NAS is not recognised by its name"
    assert not ("nas-client" =~ $NAS_NAME) "syncthing: a client of the NAS would get its address"
    let state = xdg state syncthing
    let secrets = secret-dir
    let paired = $IDENTITY.file | all {|f| secret-is-plaintext ($secrets | path join $f) }
    let differs = {|f| not ($state | path join $f | path exists) or (open --raw ($secrets | path join $f)) != (open --raw ($state | path join $f)) }
    let changed = $paired and (not ($state | path join config.xml | path exists) or ([cert.pem key.pem] | any $differs))
    let nas = $cfg.nas_address | default ""
    let versions_max_age_s = $cfg.versions_max_age_days * $DAY_S | into string
    # a new identity replaces config.xml, so its secrets are part of what api-config last set
    let identity = if $paired { $IDENTITY.file | each {|f| open --raw ($secrets | path join $f) | hash sha256 } } else { [] }
    let backups = backup-folders | to nuon
    let api_key = [
        (gui-version) $nas ($paired | into string) $versions_max_age_s ($RECONNECT_INTERVAL_S | into string) $backups
        ...$identity
    ] | str join "\n" | hash sha256

    [
        (step stignore --done=($STIGNORE_LINES | all {|l| $l in (stignore-lines) }))
        (step identity-install --done=(not $changed))
        (dropin syncthing.service services/10-background.conf --then (unit-restart syncthing.service --if-running))
        (unit-enable syncthing.service --now)
        (step api-config ($paired | into string) $versions_max_age_s $nas $backups --key $api_key)
    ]
}

# Carries a gui pairing back: config.xml only on a pairing change (syncthing rewrites it itself), a new identity only.
export def backup [cfg: record]: nothing -> nothing {
    if not (owner-unlocked) or not (platform-has homelab) { return }
    assert $meta.backup.secrets "syncthing: the backup would compare with, and write over, locked secrets"
    let state = xdg state syncthing
    let secrets = secret-dir
    let live = $IDENTITY.file | each {|f| $state | path join $f }

    if not ($live | all { path exists }) { return }
    let stored = $IDENTITY.file | where {|f| $secrets | path join $f | path exists }

    if "cert.pem" in $stored and (open --raw ($secrets | path join cert.pem)) != (open --raw ($state | path join cert.pem)) {
        error make {msg: $"syncthing: the running identity is not the one in ($secrets), dot apply --user core/syncthing installs it"}
    }

    let pairing = {|dir| open --raw ($dir | path join config.xml) | pairing-read }
    let paired = "config.xml" in $stored and (do $pairing $secrets) == (do $pairing $state)

    for f in ($IDENTITY | where {|f| $f.file not-in $stored or ($f.file == "config.xml" and not $paired) }) {
        ^install -D -m $f.mode ($state | path join $f.file) ($secrets | path join $f.file)
    }
}
