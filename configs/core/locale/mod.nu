use module.nu *
use std/assert

export const meta = {
    inputs: [/etc/vconsole.conf /etc/X11/xorg.conf.d/00-keyboard.conf /etc/localtime]
    # through localectl, their native writer
    writes: [/etc/vconsole.conf /etc/X11/xorg.conf.d/00-keyboard.conf]
}

export const options = {
    lang: {
        type: string?
        default: null
        doc: "LANG in /etc/locale.conf; detected: the one bootstrap set"
        label: "Language"
        apply: relogin
    }
    formats: {
        type: string?
        default: null
        doc: ("Locale for dates, numbers, money, units, paper and addresses (every LC_ except CTYPE, MESSAGES, COLLATE "
            + "and IDENTIFICATION); unset follows the language")
        apply: relogin
    }
    keyboard_layout: {
        type: string?
        default: null
        doc: ("xkb layout of the console, X11 and the compositor, several comma separated (de,ru) with a switch key in the "
            + "options; detected: the one bootstrap set")
        group: input
        apply: relogin
    }
    keyboard_variant: {
        type: string?
        default: null
        doc: "xkb variant, one per layout comma separated, empty for the plain one (nodeadkeys, for de,ru)"
        group: input
        apply: relogin
    }
    keyboard_options: {
        type: list<string>?
        default: null
        doc: "xkb options, e.g. ctrl:nocaps; with several layouts a switch key, grp:alt_shift_toggle for Alt+Shift"
        group: input
        apply: relogin
    }
    wifi_country: {
        type: string?
        default: null
        doc: "Wi-Fi regulatory domain (ISO 3166 alpha-2); detected: the country of the timezone, else the world domain"
        label: "Wi-Fi country"
        apply: reboot
    }
}

const LOCALE_CONF = "/etc/locale.conf"
const VCONSOLE = "/etc/vconsole.conf"
# what localectl set-x11-keymap writes and the compositor reads (desktop/hyprland); the install fills only vconsole.conf
const X11_KEYBOARD = "/etc/X11/xorg.conf.d/00-keyboard.conf"
const REGDOM = "/etc/conf.d/wireless-regdom"
const ZONES = "/usr/share/zoneinfo/zone1970.tab"
const XKB_MODEL = "pc105"
const KBD_MODEL_MAP = "/usr/share/systemd/kbd-model-map"
const LOCALE_BASE = "en_US.UTF-8"
const FORMAT_CATEGORIES = [LC_TIME LC_NUMERIC LC_MONETARY LC_PAPER LC_MEASUREMENT LC_ADDRESS LC_TELEPHONE LC_NAME]

# The xkb layout, variant and options localectl last set for X11 and the compositor; empty while it never ran.
def x11-keyboard []: nothing -> list<string> {
    let conf = if ($X11_KEYBOARD | path exists) { open --raw $X11_KEYBOARD } else { "" }
    let set = [XkbLayout XkbVariant XkbOptions] | each {|key|
        $conf | parse --regex ('"' + $key + '"\s+"(?<v>[^"]*)"') | get --optional 0.v | default ""
    }
    assert (($set | length) == 3) "x11-keyboard: system compares layout, variant and options by place"
    $set
}

# The console keymap kbd-model-map pairs with an xkb layout and variant: current when it does, else its first, or null.
export def console-keymap [layout: string, variant: string, current: string, map: string]: nothing -> any {
    assert ($layout != "") "console-keymap: no layout to look up"
    # not localectl's conversion: it weighs the model and turns us into us-acentos, with dead ' and " keys
    let want = {layout: ($layout | split row "," | first), variant: ($variant | split row "," | first | default --empty "-")}
    let rows = $map | lines | where not ($it =~ '^\s*(#|$)') | parse --regex '^(?<console>\S+)\s+(?<layout>\S+)\s+\S+\s+(?<variant>\S+)'
    | where layout == $want.layout and variant == $want.variant | get console

    let chosen = if $current in $rows { $current } else { $rows | get --optional 0 }
    assert ($chosen == null or $chosen =~ '^\S+$') $"console-keymap: localectl takes one name, not ($chosen)"
    $chosen
}

def zone-country []: nothing -> any {
    let zone = try { ^readlink /etc/localtime | str replace --regex '^.*zoneinfo/' '' } catch { return null }
    if not ($ZONES | path exists) { return null }
    let country = open --raw $ZONES | lines | where not ($it | str starts-with "#") | split column "\t" codes coord zone
    | where zone == $zone | get --optional 0.codes | default "" | split row "," | get --optional 0
    assert ($country in [null ""] or $country =~ '^[A-Z]{2}$') $"zone-country: ($country) is no country code"
    $country
}

export def detect [cfg: record]: nothing -> record {
    let locale = env-file-load $LOCALE_CONF
    let console = env-file-load $VCONSOLE
    let regdom = env-file-load $REGDOM

    let found = {
        lang: ($locale.LANG? | default null)
        formats: ($locale.LC_TIME? | default null)
        keyboard_layout: ($console.XKBLAYOUT? | default null)
        keyboard_variant: ($console.XKBVARIANT? | default "")
        keyboard_options: ($console.XKBOPTIONS? | default "" | split row "," | where $it != "")
        wifi_country: ($regdom.WIRELESS_REGDOM? | default (zone-country))
    }
    assert equal ($found | columns | sort) ($options | columns | sort) "locale: an option without its detected value"
    assert not ("" in $found.keyboard_options) "locale: an empty xkb option"
    $found
}

export def system [cfg: record] {
    # WSL skips the install's locale question and its image may ship no LANG at all
    let lang = $cfg.lang | default (if $env.FORM_FACTOR? == "wsl" { $LOCALE_BASE } else { null })
    let locales = [$lang $cfg.formats $LOCALE_BASE] | compact | uniq
    let locale_gen = $locales | each { $"($in) ($in | split row '.' | get --optional 1 | default 'UTF-8')\n" } | str join
    let formats = if $cfg.formats == null { [] } else { $FORMAT_CATEGORIES | each {|c| [$c $cfg.formats] } }
    assert ($LOCALE_BASE in $locales) $"locale: ($LOCALE_BASE) is every program's fallback, it is always generated"
    # glibc refuses LC_ALL here, and the doc keeps messages and sorting to the language
    assert ($FORMAT_CATEGORIES | all { $in not-in [LC_ALL LC_CTYPE LC_MESSAGES LC_COLLATE] }) "locale: formats would change the language"
    let conf = [[LANG $lang]] ++ $formats | where $it.1 != null | each { $"($in.0)=($in.1)" }
    assert (($conf | where { str starts-with "LANG=" } | length) <= 1) "locale: LANG set twice"
    let keyboard = [$cfg.keyboard_layout ($cfg.keyboard_variant | default "") ($cfg.keyboard_options | default [] | str join ",")]
    let current = x11-keyboard
    assert equal ($keyboard | length) ($current | length) "locale: the keymap would be set again on every run"
    let console_now = env-file-load $VCONSOLE | get --optional KEYMAP | default ""

    let console = if $cfg.keyboard_layout == null or not ($KBD_MODEL_MAP | path exists) { null } else {
        console-keymap $cfg.keyboard_layout ($cfg.keyboard_variant | default "") $console_now (open --raw $KBD_MODEL_MAP)
    }

    [
        (file-text /etc/locale.gen $locale_gen --generated --then [locale-gen])
        (if ($conf | is-not-empty) { file-text $LOCALE_CONF ($conf | to text) --generated })
        (if $cfg.keyboard_layout != null and $env.FORM_FACTOR? != "wsl" and $keyboard != $current {
            exec keymap ([localectl set-x11-keymap --no-convert $cfg.keyboard_layout $XKB_MODEL] ++ ($keyboard | skip 1))
        })
        (if $console != null and $env.FORM_FACTOR? != "wsl" and $console != $console_now {
            exec console-keymap [localectl set-keymap --no-convert $console]
        })
        (if $cfg.wifi_country != null and ($REGDOM | path exists) {
            file-text $REGDOM $"WIRELESS_REGDOM=\"($cfg.wifi_country)\"\n" --generated
        })
    ]
}
