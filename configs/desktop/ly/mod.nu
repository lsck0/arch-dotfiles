use module.nu *
use std/assert
use ../../base/bootvine/mod.nu [CONSOLE_PALETTE palette-channels]
use ../../base/pam/mod.nu [human-logins]

# core/locale's language picks the greeter's
export const meta = {packages: {pacman: [ly]}, reads: [core/locale]}

export const options = {
    clock: {type: string?, default: "%H:%M:%S", doc: "The greeter's clock, a strftime format; unset, no clock", label: "Login clock"}
    session: {
        type: string
        default: "Hyprland"
        choices: [Hyprland Plasma]
        doc: "Session preselected for a user ly has not seen yet; ly remembers each user's last one"
        label: "Default session"
    }
}

const ETC = "/etc/ly"
const SESSIONS = $ETC | path join sessions
# ly lists these after the wayland ones, so save-defaults' indexes hold
const XSESSIONS = $ETC | path join xsessions
const SAVE = $ETC | path join save.txt
const LANG_DIR = $ETC | path join lang
const LANG_FALLBACK = "en"
# ly puts one space between key hints; no-break spaces widen the gap, the ini parser trims plain ones
const HINT_GAP = "\u{a0}\u{a0}\u{a0}"
const HINT_KEYS = '^(shutdown|restart|sleep|hibernate|toggle_password|brightness_down|brightness_up) = '

# ly's own lang file for a LANG (de_DE.UTF-8: de_DE.ini, else de.ini), else the english one.
def lang-stock [lang: any]: nothing -> path {
    let code = $lang | default "" | split row "." | first
    assert ($code !~ '/') $"ly: ($lang) leads out of ($LANG_DIR)"
    assert ($LANG_FALLBACK | is-not-empty) "ly: no fallback language"
    [$code ($code | split row "_" | first)] | where $it != "" | each { $LANG_DIR | path join $"($in).ini" }
        | where { path exists } | get --optional 0 | default ($LANG_DIR | path join $"($LANG_FALLBACK).ini")
}

# The stock lang with F4's hint as reboot-to-firmware, so a ly update keeps the rest in step.
def lang-render [stock: path]: nothing -> string {
    let lines = open --raw $stock | lines
    let lines = if ($lines | any { str starts-with "hibernate = " }) { $lines } else { $lines | append "hibernate = " }

    # ly shows the first of two, and F4 reboots either way
    assert equal ($lines | where ($it | str starts-with "hibernate = ") | length) 1 $"ly: ($stock) holds hibernate more than once"
    assert (open --raw config/config.ini | str contains "--firmware-setup") "ly: F4's hint promises a firmware reboot"

    $lines | each {|line|
        let line = if ($line | str starts-with "hibernate = ") { "hibernate = reboot to firmware" } else { $line }
        if $line =~ $HINT_KEYS { $"($line)($HINT_GAP)" } else { $line }
    } | to text
}

export def system [cfg: record] {
    let sessions = [config/sessions/hyprland.desktop config/sessions/plasma.desktop]
    let named = $sessions | each { open --raw $in | lines | parse "Name={name}" | get 0.name }
    assert equal ($named | sort) ($options.session.choices | sort) "ly: the option offers other sessions than the ones installed"
    # ly's lang, sessions and hibernate_cmd point at what is written below
    let config = open --raw config/config.ini
    assert ($config =~ '(?m)^lang = lsck0$') "ly: config.ini reads another lang file than lsck0.ini"
    assert ($config =~ $"\(?m\)^waylandsessions = ($SESSIONS)$") $"ly: config.ini reads its sessions outside ($SESSIONS)"
    assert ($config =~ $"\(?m\)^xsessions = ($XSESSIONS)$") $"ly: config.ini reads its X11 sessions outside ($XSESSIONS)"
    let stock = lang-stock $cfg.deps?."core/locale"?.lang?
    let foreign = if not ($SESSIONS | path exists) { [] } else {
        ls $SESSIONS | get name | where ($it | path basename) not-in ($sessions | path basename)
    }

    [
        # ly starts before /home is mounted, so every file is a real one in /etc
        (file-render config/config.ini ($ETC | path join config.ini) {CLOCK: ($cfg.clock | default "null")})
        (if ($stock | path exists) { file-text ($LANG_DIR | path join lsck0.ini) (lang-render $stock) })
        (if ($foreign | is-not-empty) { exec "foreign sessions" [rm --force ...$foreign] })
        (files-into $SESSIONS ...$sessions)
        (files-into $XSESSIONS config/xsessions/xfce.desktop)
        (step save-defaults $cfg.session)
        (file-text ($ETC | path join vtrgb) (palette-channels $CONSOLE_PALETTE | to text))
        (unit-file services/ly.service)
        ([palette.conf cursor.conf stage.conf log-filter.conf shutdown.conf] | each { dropin ly.service $"services/($in)" })
        (unit-disable ly@tty1.service)
        (unit-enable ly.service)
        (unit-disable getty@tty1.service)
    ]
}

# Seeds the session for users ly has not seen yet; ly keeps the known rows current itself (save=true).
export def save-defaults [session: string]: nothing -> nothing {
    # ly 1.4.1 lists its shell at 0, then the sessions in readdir order (no sort), so -U as ly does
    assert ($session in $options.session.choices) $"ly: no session ($session)"
    let names = ^ls -U $SESSIONS | lines
    let index = $names | enumerate | where {|s| open --raw ($SESSIONS | path join $s.item) | lines | any { $in == $"Name=($session)" } }
        | get --optional 0.index | default 0 | $in + 1

    let rows = if ($SAVE | path exists) { open --raw $SAVE | lines } else { ["1"] }
    let known = $rows | skip 1 | each { split row ":" | first }
    let added = ["root"] ++ (human-logins) | where $it not-in $known | each { $"($in):($index)" }

    # row 0 is the index of the last login's row: a list that starts with a user's row would lose it
    assert equal ($added | uniq --repeated) [] $"ly: a user twice in ($SAVE)"
    $rows ++ $added | to text | save --force $SAVE
    ^chmod 644 $SAVE
}
