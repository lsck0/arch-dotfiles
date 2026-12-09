# `dot secrets audit`: credential ages against their last rotation, plus the recovery drill.

use ../../../../scripts/lib/modules.nu [modules-discover]
use ../../../../scripts/lib/proc.nu [notify]
use ../../../../scripts/lib/secrets.nu [secret-is-plaintext secrets-wanted]
use ../../../../scripts/lib/state.nu [xdg]
use ../../boot/luks/scripts/luks-root.nu [luks-header-name]

const REPO = path self ../../../..
const PLATFORMS = path self ../../../../platforms
const SECRETS = path self ../../../secrets/keys
const KEY_DIR = path self ../config
const OWNER_DIR = path self ../../../secrets/yubikey
const ROTATION = path self ../../../secrets/keys/rotation.txt
const WITNESS = path self ../../../secrets/keys/pgp/private.asc
const DRILL = "recovery-drill"
const DRILL_HOW = 'RECOVERY.md "Test it", then dot secrets audit drilled'
const REMIND_STATE = "secrets-audit/reminded"
const REMIND_EVERY = 28day
const SEALED_HEADER_BYTES = 4096
const HOST = "{host}"
# what a module's meta.secrets names and keys/ does not hold yet, as globs over the path with its host filled in
const UNBACKED = [
    # base/wazuh's enrollment password lives in the homelab's sops; Luca copies it over
    "wazuh-enrollment-password"
]
# keys the homelab copies from here through its secrets-sync (`dotfiles:<path>` sources in its src): a missing one
# stops the lab's sync, and a rotated one reaches the lab only with its next sync
export const LAB_SOURCED = [claude-oauth-token ntfy-desktop-token ntfy-phone-token samba-homelab taskwarrior-client-id]
# the first matching glob decides, so a narrower one stands before the wider one that would swallow it
export const CLASSES = [
    [glob class];
    ["wireguard/*.conf" wireguard] ["wireguard/*.png" -] [ssh/private.asc ssh] [ssh/passphrase ssh]
    ["initramfs-ssh/*/sshkeydir/.ed25519.sk" ssh] ["yubikey/ssh-*" ssh] ["gh/*/token" api] [googleapi api] [sdd_github api] [de-arrow-key api]
    [ntfy-desktop-token api] [ntfy-phone-token api] [trmnl-claude.env api] ["calendar/*" api] [hermes-anthropic.env api] [protonvpn-netns.conf api] ["taskwarrior-*" api]
    [forgejo.env api] [registry.env api] [sccache.env api] ["alloy/*" api] [claude-oauth-token api]
    [samba-homelab password] [wifi password] [syncthing/gui-password password] [pgp/private.asc identity]
    [pgp/vorrh-private.asc identity] [age.txt identity] [age-recovery-key.txt identity] ["syncthing/*/key.pem" identity]
    ["*.pub*" -] ["*/public.asc" -] ["pgp/*-public.asc" -] ["syncthing/*" -] ["initramfs-ssh/*" -] ["ssh-host/*" -]
    ["luks-headers/*" -] [rotation.txt -] [home-gateways -] [trusted-gateways -] [diablo2/cd-keys -]
    [weather-location.coords -]
    ["claude/*" -] ["caido/*" -] ["modrinth/*" -] ["obs/*" -] ["proton/*" -]
    # the lab rotates these; each is a copy (grafana-mcp-token until programming/grafana reads nas.tokens, then removed)
    [wazuh-enrollment-password -] [grafana-mcp-token -]
]
const MAX_DAYS = {wireguard: 365, api: 365, ssh: 730, password: 730, identity: 1825, recovery-drill: 365}

def finding [level: string, text: string]: nothing -> record { {level: $level, text: $text} }

def glob-matches [glob: string, path: string]: nothing -> bool {
    $path =~ ('^' + ($glob | str replace --all '.' '\.' | str replace --all '*' '.*') + '$')
}

# The class of a path under keys/: "-" for none to rotate, "" for a path CLASSES does not know.
export def secret-class [path: string]: nothing -> string {
    $CLASSES | where {|row| glob-matches $row.glob $path } | get --optional 0.class | default ""
}

def rotation-recorded [path: string]: nothing -> string {
    if not ($ROTATION | path exists) { return "" }
    open --raw $ROTATION | lines | split column " " path date | where path == $path
    | get --optional date | last | default ""
}

# Every path's newest date in rotation.txt, read once for the whole audit.
def rotations-recorded []: nothing -> record {
    if not ($ROTATION | path exists) { return {} }
    # a line without a date is no record: its path falls back to git, as one never recorded
    open --raw $ROTATION | lines | split column " " path date | where {|r| ($r.date? | default "") != "" }
    | each {|r| [$r.path $r.date] } | into record
}

# Every path's last add or change, newest first in one git log: a log --follow per path cost 400 ms an audit.
def changes-committed []: nothing -> record {
    # awk keeps each path's first (newest) date; a fold over the whole log copies its record on every line
    ^git -C $SECRETS log --relative --diff-filter=AM --format=@%cs --name-only
    | ^awk '/^@/ { day = substr($0, 2); next } NF && !seen[$0]++ { print $0 "\t" day }'
    | lines | split column "\t" path day | each {|r| [$r.path $r.day] } | into record
}

# recorded, committed: rotations-recorded and changes-committed. A renamed file is in neither: its log follows it.
def rotation-date [path: string, recorded: record, committed: record]: nothing -> string {
    let recorded_day = $recorded | get --optional $path
    if $recorded_day != null { return $recorded_day }
    let committed_day = $committed | get --optional $path
    if $committed_day != null { return $committed_day }
    let followed = ^git -C $SECRETS log -1 --follow --diff-filter=AM --format=%cs -- $path | str trim
    if $followed != "" { return $followed }
    ls ($SECRETS | path join $path) | get 0.modified | format date "%F"
}

def days-since [day: string]: nothing -> int {
    ((date now) - ($day | into datetime --timezone local)) / 1day | math floor
}

def held []: nothing -> list<string> {
    ^git -C $SECRETS ls-files -z --cached --others --exclude-standard | split row "\u{0}" | where $it != ""
}

# The hostnames {host} stands for: the platforms on the homelab, the machines that hold credentials of their own.
def secret-hosts []: nothing -> list<string> {
    glob ($PLATFORMS | path join "*.nuon") --exclude ["**/*.options.nuon"] | each { open $in }
    | where {|p| $p.hostname? != null and $p.facts?.homelab? == true } | get hostname | sort
}

# Declared secrets that held lacks: root gets only what exists, so a renamed file silently never arrives.
export def declared-findings [declared: list<record>, hosts: list<string>, held: list<string>]: nothing -> list<record> {
    let missing = $declared | each {|d|
        if ($d.entry | str contains $HOST) { $hosts | each {|h| $d.entry | str replace --all $HOST $h } } else { [$d.entry] }
        | where $it not-in $held
        | each {|path| {module: $d.module, path: $path, unbacked: ($UNBACKED | where {|glob| glob-matches $glob $path } | get --optional 0)} }
    } | flatten
    let fails = $missing | where unbacked == null | each {|m|
        finding fail $"no configs/secrets/keys/($m.path), which ($m.module) names in meta.secrets: root is never handed it"
    }
    let notes = $missing | where unbacked != null | group-by unbacked --to-table | each {|g|
        finding note $"configs/secrets/keys/($g.unbacked) \(($g.items.module | uniq | str join ' ') meta.secrets\) not backed up yet: ($g.items | length) files"
    }
    $fails ++ $notes
}

# LAB_SOURCED keys held lacks: the lab's secrets-sync fails on a missing dotfiles: source.
export def lab-sourced-findings [held: list<string>]: nothing -> list<record> {
    $LAB_SOURCED | where $it not-in $held | each {|path|
        finding fail $"no configs/secrets/keys/($path), which the homelab's secrets-sync copies: its sync stops"
    }
}

def declared []: nothing -> list<record> {
    modules-discover $REPO [] | each {|m| $m.meta.secrets? | default [] | each {|entry| {module: $m.id, entry: $entry} } } | flatten
}

def credentials [paths: list<string>]: nothing -> list<record> {
    let recorded = rotations-recorded
    let committed = changes-committed
    $paths | each {|path|
        let class = secret-class $path
        if $class == "-" { return null }
        if $class == "" {
            return (finding note $"configs/secrets/keys/($path) has no class, add it to CLASSES in configs/base/yubikey/scripts/audit.nu")
        }
        let day = rotation-date $path $recorded $committed
        let limit = $MAX_DAYS | get $class
        let age = days-since $day
        if $age > $limit {
            let why = $"last rotated ($day), ($age) days ago, limit ($limit)"
            finding fail $"configs/secrets/keys/($path) \(($class)\) ($why); rotate it, then dot secrets audit rotated ($path)"
        } else {
            finding ok $"configs/secrets/keys/($path) \(($class)\) ($day), ($age) of ($limit) days"
        }
    } | compact
}

def recovery []: nothing -> list<record> {
    let file = $OWNER_DIR | path join recipients.txt
    let recipients = if ($file | path exists) {
        open --raw $file | lines | where ($it | str starts-with age1) | length
    } else { 0 }
    let sealed = $KEY_DIR | path join secrets.key.age
    let stanzas = if ($sealed | path exists) {
        open --raw $sealed | first $SEALED_HEADER_BYTES | decode utf-8 | lines
        | where ($it | str starts-with "-> X25519 ") | length
    } else { 0 }
    let luks = ^lsblk -nro FSTYPE | lines | any { $in == crypto_LUKS }
    let drilled = rotation-recorded $DRILL
    [
        (if $recipients == 0 {
            let file = "configs/secrets/yubikey/recipients.txt"
            finding fail $"($file) holds no paper age recipient, losing every yubikey loses configs/secrets/"
        } else if $stanzas < $recipients {
            let sealed = $"sealed to ($stanzas) of ($recipients) recipients.txt keys"
            finding fail $"secrets.key.age is ($sealed), reseal: dot secrets seal"
        })
        (if $luks and not ($SECRETS | path join (luks-header-name) | path exists) {
            finding fail $"no configs/secrets/keys/(luks-header-name), run configs/base/boot/luks/scripts/header-backup.nu"
        })
        (if $drilled == "" {
            finding note $"recovery drill never recorded: ($DRILL_HOW)"
        } else if (days-since $drilled) > $MAX_DAYS.recovery-drill {
            finding note $"recovery drill last done ($drilled), (days-since $drilled) days ago: ($DRILL_HOW)"
        } else {
            finding ok $"recovery drill ($drilled), (days-since $drilled) of ($MAX_DAYS.recovery-drill) days"
        })
    ] | compact
}

# Findings {level: ok|note|fail, text}; one note when secrets are not pulled or locked.
export def audit-findings []: nothing -> list<record<level: string, text: string>> {
    if not (secrets-wanted) { return [(finding note "this profile has no secrets capability, nothing audited")] }
    if not (secret-is-plaintext $WITNESS) {
        return [(finding note "configs/secrets/ is locked, nothing audited: dot secrets unlock")]
    }
    let held = held
    (credentials $held) ++ (declared-findings (declared) (secret-hosts) $held) ++ (lab-sourced-findings $held) ++ (recovery)
}

# Prints the findings (--brief: only "fail|note <text>"); exits 1 on a fail.
export def audit-run [--brief]: nothing -> nothing {
    let found = audit-findings
    let shown = if $brief { $found | where level != ok } else { $found }
    let label = if $brief { {fail: "fail ", note: "note "} } else { {fail: "FAIL  ", note: "note  ", ok: "ok    "} }
    $shown | each {|f| $"($label | get $f.level)($f.text)" } | str join "\n" | if $in != "" { print $in }
    if ($found | any { $in.level == fail }) { exit 1 }
}

# Records paths under configs/secrets/keys as rotated today in rotation.txt.
export def audit-rotated [...paths: string]: nothing -> nothing {
    if not (secret-is-plaintext $WITNESS) { error make {msg: "secrets is locked, unlock it first"} }
    if ($paths | is-empty) { error make {msg: "rotated <path under configs/secrets/keys/...>"} }
    let missing = $paths | where {|p| $p != $DRILL and not ($SECRETS | path join $p | path exists) }
    if ($missing | is-not-empty) { error make {msg: $"no configs/secrets/keys/($missing.0)"} }
    let today = date now | format date "%F"
    let kept = if ($ROTATION | path exists) {
        open --raw $ROTATION | lines | where ($it | split row " " | first) not-in $paths
    } else { [] }
    $kept ++ ($paths | each { $"($in) ($today)" }) | sort | to text | save --force $"($ROTATION).new"
    mv --force $"($ROTATION).new" $ROTATION
    print $"audit: recorded ($paths | str join ' ') on ($today) in configs/secrets/keys/rotation.txt, dot sync commits it"
    let lab = $paths | where $it in $LAB_SOURCED
    if ($lab | is-not-empty) {
        print $"audit: the homelab copies ($lab | str join ' '): after dot sync, ask homelab-* for a sync"
    }
}

export def audit-drilled []: nothing -> nothing { audit-rotated $DRILL }

# A notification when the recovery drill is due, at most every REMIND_EVERY; unrecorded if none was shown.
export def audit-remind []: nothing -> nothing {
    if not (secret-is-plaintext $WITNESS) { return }
    let drilled = rotation-recorded $DRILL
    if $drilled != "" and (days-since $drilled) <= $MAX_DAYS.recovery-drill { return }
    let state = xdg state $REMIND_STATE
    if ($state | path exists) and (ls $state | get 0.modified) > ((date now) - $REMIND_EVERY) { return }
    let how = 'RECOVERY.md "Test it": unlock a scratch clone with the paper key, then dot secrets audit drilled'
    let body = $"last: ($drilled | default --empty never). ($how)"
    if not (notify secrets "Recovery drill due" $body) { return }
    mkdir ($state | path dirname)
    touch $state
}
