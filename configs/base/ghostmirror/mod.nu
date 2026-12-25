# before module.nu: its exec would shadow the builtin exec the script parses with
use scripts/mirrorlist-update.nu [COUNTRIES_FILE HOMELAB_FILE MIRRORLIST MODES mirrorlist-swap]
use std/assert
use module.nu *
use ../../../platforms/homelab.nu [HOMELAB]

# volatile: the homelab mirror is added only when it answers, so a run away from home retries on the next apply
export const meta = {packages: {pacman: [ghostmirror]}, volatile: true}

export const options = {
    homelab_mirror: {
        type: string?
        default: $HOMELAB.mirror.arch
        doc: "A homelab pacman mirror's URL ($repo and $arch as in a mirrorlist), put first on a homelab machine; default the lab's"
    }
    mirror_countries: {
        type: list<string>?
        default: null
        doc: ("Countries the monthly rebuild ranks mirrors from, as ghostmirror -c names them (Germany, \"United States\"); "
            + "unset, the ones the install ranked, else Central Europe")
        label: "Mirror countries"
    }
}

const UPDATE_TIMEOUT_S = 600

export def system [cfg: record] {
    if $cfg.homelab_mirror != null and $cfg.homelab_mirror !~ '^https?://\S+$' {
        error make {msg: $"ghostmirror: homelab_mirror ($cfg.homelab_mirror) is no URL"}
    }
    let odd = $cfg.mirror_countries | default [] | where $it =~ '[,\n]'
    if ($odd | is-not-empty) { error make {msg: $"ghostmirror: mirror_countries takes one country per entry: ($odd | to nuon)"} }
    let unit = open --raw services/ghostmirror.service
    assert ($unit =~ '(?m)^ExecStart=/usr/local/bin/mirrorlist-update @MODE@$') "ghostmirror: both units would run the same mode"
    let homelab = if (platform-has homelab) and $cfg.homelab_mirror != null { $"Server=($cfg.homelab_mirror)" }

    [
        (file-copy scripts/mirrorlist-update.nu /usr/local/bin/mirrorlist-update --mode 755)
        (if $homelab != null { file-text $HOMELAB_FILE $"($homelab)\n" })
        (if ($cfg.mirror_countries | is-not-empty) { file-text $COUNTRIES_FILE $"($cfg.mirror_countries | str join ',')\n" })
        (step place ($homelab | default ""))
        (unit-file services/ghostmirror.service --values {DESCRIPTION: "Sort the pacman mirrorlist with ghostmirror", MODE: sort})
        (unit-timer ghostmirror.timer "Weekly ghostmirror sorting" --calendar weekly --delay 30m --ac-power --enable --now)
        (unit-file services/ghostmirror.service --name ghostmirror-refresh.service
            --values {DESCRIPTION: "Rebuild ghostmirror mirror pool from upstream", MODE: rebuild})
        (unit-timer ghostmirror-refresh.timer "Monthly ghostmirror mirror pool rebuild" --calendar monthly --delay 1h
            --ac-power --enable --now)
    ]
}

# homelab exits 0 when the lab mirror does not answer (away), so any failure here is a real one
def mirrorlist-run [mode: string, ...args: string]: nothing -> bool {
    assert ($mode in $MODES) $"mirrorlist-run: no mode ($mode)"
    let run = ^timeout $UPDATE_TIMEOUT_S /usr/local/bin/mirrorlist-update $mode ...$args | complete

    if $run.exit_code != 0 {
        print --stderr $"mirrorlist-update ($mode) failed \(exit ($run.exit_code)\): ($run.stderr | str trim)"
    }

    $run.exit_code == 0
}

# homelab: the wanted Server line or empty; not HOMELAB_FILE, stale until the orphan removal after this step.
export def place [homelab: string]: nothing -> nothing {
    assert ($homelab == "" or ($homelab | str starts-with "Server=")) $"place: ($homelab) is no Server line"
    let fallback = open --raw config/mirrorlist | lines
    assert ($fallback | any { str starts-with "Server=https://" }) "place: the committed fallback names no https mirror"
    let linked = ($MIRRORLIST | path type) == "symlink"

    if $linked or not (open --raw $MIRRORLIST | lines | any { str starts-with "# lastsync" }) {
        if (mirrorlist-run rebuild) {
            mirrorlist-run sort | ignore
        } else if $linked or not (open --raw $MIRRORLIST | lines | any { str starts-with "Server" }) {
            mirrorlist-swap $fallback
        }
    }

    mirrorlist-run homelab $homelab | ignore
}
