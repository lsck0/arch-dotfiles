#!/usr/bin/env -S nu --no-config-file
# aa: per-machine apparmor modes (flags.d/include.d manual.conf), layered over the dotfiles baseline

use std/assert

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib usage.nu) [die]
use ($REPO | path join configs base apparmor scripts profile-flags.nu) [
    BASELINE_FLAGS ETC MANUAL_FLAGS MARKER OWN_SUFFIX text-mode upstream-files
]

const INCLUDE = "/etc/apparmor/include.d/manual.conf"
const MODES = [enforce complain unconfined]

def aa-required []: nothing -> nothing {
    if (which aa-install | is-empty) {
        die "apparmor.d (aa-install) is not installed"
    }
}

def available []: nothing -> list<string> {
    aa-required

    let etc = if ($ETC | path exists) { ls $ETC | where type == file | get name } else { [] }

    # an own profile's <name>.dotfiles and the <name>.apparmor.d that replaces a stock profile are both <name>
    let names = (upstream-files) ++ $etc | path basename | str replace --regex $'($OWN_SUFFIX)$|\.apparmor\.d$' ''
        | uniq | sort

    assert ("" not-in $names) "available: a file named only by its suffix"
    assert (not ($names | any { str ends-with $OWN_SUFFIX })) $"available: a name still carries ($OWN_SUFFIX)"
    assert (not ($names | any { str ends-with ".apparmor.d" })) "available: a name still carries .apparmor.d"
    assert (not ($names | any { str contains "/" })) "available: a name is a path"
    $names
}

def sudo-save [file: path]: string -> nothing {
    let text = $in
    # tee empties the file first: a lost text would leave a profile or a mode table blank
    assert ($text != "") $"sudo-save: nothing to write to ($file)"
    assert ($text | str ends-with "\n") $"sudo-save: ($file) would end mid line"
    assert ($file =~ '^/etc/apparmor(\.d)?/') $"sudo-save: ($file) is not apparmor's"
    $text | ^sudo tee $file | ignore
}

def mode-set [profile: string, mode: string]: nothing -> nothing {
    assert ($mode in $MODES) $"mode-set: no mode ($mode)"
    if $profile not-in (available) {
        die $"no apparmor.d profile named '($profile)' \(try: aa list ($profile)\)"
    }

    # the baseline's extra flags (attach_disconnected, ...) stay with the new mode
    let baseline = if ($BASELINE_FLAGS | path exists) {
        open --raw $BASELINE_FLAGS | parse --regex '(?m)^(?<name>\S+)[ \t]+[^,\s]*(?<rest>\S*)' | where name == $profile | get rest
    } else { [] }
    # the apply writes one row per profile: two rows' flags would run into one word
    assert (($baseline | length) <= 1) $"mode-set: ($BASELINE_FLAGS) lists ($profile) ($baseline | length) times"
    let extra = $baseline | str join
    assert ($extra == "" or ($extra | str starts-with ",")) $"mode-set: extra flags ($extra) would join the mode"
    let row = $"($profile) ($mode)($extra)"
    assert equal ($row | split row --regex '\s+' | length) 2 $"mode-set: ($row | to nuon) is not one name and its flags"

    ^sudo touch $INCLUDE $MANUAL_FLAGS
    open --raw $MANUAL_FLAGS | lines | where ($it | split row --regex '\s+' | first) != $profile
    | append $row | collect | to text | sudo-save $MANUAL_FLAGS

    let file = $ETC | path join $"($profile)($OWN_SUFFIX)"
    if ($file | path exists) and (open --raw $file | lines | any { $in == $MARKER }) {
        let text = open --raw $file | text-mode $mode
        assert ($text | lines | any { $in == $MARKER }) $"mode-set: ($profile) would lose the marker the next run knows it by"
        $text | sudo-save $file
        ^sudo apparmor_parser --replace --write-cache $file
    } else {
        if $profile not-in (open --raw $INCLUDE | lines) { $"($profile)\n" | ^sudo tee --append $INCLUDE | ignore }
        ^sudo aa-install --install
    }

    let kept = open --raw $MANUAL_FLAGS | lines | where ($it | split row --regex '\s+' | first) == $profile
    assert equal $kept [$row] $"mode-set: ($MANUAL_FLAGS) does not hold ($profile)'s one row"
    print $"aa: ($profile) -> ($mode) \(reboot-safe\)"
}

# Show the loaded profiles and their modes, plus your manual choices.
def main []: nothing -> nothing {
    aa-required

    # aa-install reads both tables and lets the manual one win
    assert (($MANUAL_FLAGS | path dirname) == ($BASELINE_FLAGS | path dirname)) $"aa: ($MANUAL_FLAGS) is not beside the baseline"
    print "# loaded profiles and modes"
    ^sudo aa-status --show=profiles
    print "" $"# your manual choices \(($MANUAL_FLAGS)\)"

    if ($MANUAL_FLAGS | path exists) { open --raw $MANUAL_FLAGS | print --no-newline } else { print "  (none yet)" }
}

# List apparmor.d's profile names; a filter that matches nothing shows all.
def "main list" [filter?: string]: nothing -> nothing {
    let all = available
    # each is a name mode-set takes back as its argument
    assert (not ($all | any { $in =~ '\s' })) "main list: a name with a space cannot be typed or tabled"
    let matched = if $filter == null { [] } else { $all | where ($it | str lowercase) =~ ($filter | str lowercase) }
    let shown = if ($matched | is-empty) { $all } else { $matched }
    assert (($shown | is-empty) == ($all | is-empty)) "main list: nothing shown although there are profiles"
    print ($shown | str join "\n")
}

# Confine a profile and block violations.
def "main enforce" [profile: string]: nothing -> nothing { mode-set $profile enforce }

# Confine a profile but only log violations.
def "main complain" [profile: string]: nothing -> nothing { mode-set $profile complain }

# Stop confining a profile (an unconfined profile, so it holds over the baseline).
def "main off" [profile: string]: nothing -> nothing { mode-set $profile unconfined }
