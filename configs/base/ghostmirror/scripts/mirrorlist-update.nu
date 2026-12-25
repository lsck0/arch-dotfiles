#!/usr/bin/nu --no-config-file

use std/assert

const SELF = path self
const PACMAN_DIR = "/etc/pacman.d"
export const MIRRORLIST = $"($PACMAN_DIR)/mirrorlist"
export const HOMELAB_FILE = $"($PACMAN_DIR)/homelab-mirror"
# bootstrap writes it after ranking on the install iso
export const COUNTRIES_FILE = $"($PACMAN_DIR)/mirror-countries"
const COUNTRIES = "Germany,France,Switzerland,Austria,Poland,Denmark,Netherlands"
export const MODES = [sort rebuild homelab]
const MIRRORS_MAX = 30
const MIRRORS_MIN = 10
const USER_DEFINED = "## Used Defined"
const PROBE_TIMEOUT_S = 2
# base/networkmanager's home links (70-home-network) and the homelab tunnel
const HOME_NETWORK = "/run/home-network"
const WG_LINK = "/sys/class/net/wg0"
const HOMELAB_COMMENT = (
    "# homelab mirror: lan-direct at home and over wireguard, the public mirrors below are the away fallback"
)

# the comment, its Server line and the blank after it
const HOMELAB_ENTRY_LINES = 3

def rank [mode: string, out: path]: nothing -> list<string> {
    assert ($mode in [sort rebuild]) $"rank: ($mode) ranks nothing"
    # a stopped run leaves out half written: the live list only ever changes by a rename
    assert ($out != $MIRRORLIST) "rank: ghostmirror would write the live list"

    assert ($COUNTRIES !~ '\s') $"rank: ghostmirror takes the countries as one comma list: ($COUNTRIES)"

    if $mode == "sort" {
        ^ghostmirror -uml $MIRRORLIST $out -s light -S state,outofdate,morerecent,estimated,speed
    } else {
        let countries = try { open --raw $COUNTRIES_FILE | str trim } catch { "" }
            | if $in == "" { $COUNTRIES } else { $in }

        ^ghostmirror -l $out -c $countries -L $MIRRORS_MAX -T https -S state,outofdate,morerecent,ping
    }

    # https only: the databases are unsigned, a plain-http mirror could replay a stale one and hold updates back.
    let ranked = open --raw $out | lines | where {|l| not ($l | str starts-with "Server=http://") }
    let plain = $ranked | where $it =~ '^\s*Server\s*=\s*http:'
    if ($plain | is-not-empty) { error make {msg: $"mirrorlist-update: a plain-http mirror got through: ($plain | first)"} }
    $ranked
}

export def mirrorlist-swap [lines: list<string>]: nothing -> nothing {
    if not ($lines | any { $in =~ '^Server\s*=' }) { error make {msg: "mirrorlist-update: a list without a server, keeping the current one"} }
    assert (not ($lines | any { str contains "\n" })) "mirrorlist-swap: one entry holds several lines"
    $lines | to text | save --force $"($MIRRORLIST).new"
    mv --force $"($MIRRORLIST).new" $MIRRORLIST
}

# Whether the mirror of a Server line serves core.db.
def answers [line: string]: nothing -> bool {
    assert ($line | str starts-with "Server=") $"answers: ($line) is no Server line"
    let probe = $line | str replace "Server=" "" | str replace '$repo' core | str replace '$arch' x86_64
        | $"($in)/core.db"

    (^curl -fs -m $PROBE_TIMEOUT_S -r 0-0 -o /dev/null $probe | complete).exit_code == 0
}

# The lab mirror is reached only through the lab, a home link or wg0; anywhere else a probe only waits out its timeout.
def homelab-reachable [line: string]: nothing -> bool {
    let home = ($HOME_NETWORK | path exists) and (open --raw $HOME_NETWORK | str trim) != ""
    ($home or ($WG_LINK | path exists)) and (answers $line)
}

# Drops every homelab entry (comment, Server line, blank separator) whose Server line is not keep.
export def homelab-drop [lines: list<string>, keep: string]: nothing -> list<string> {
    assert ($keep == "" or ($keep | str starts-with "Server=")) $"homelab-drop: ($keep) is no Server line, it would keep nothing"
    let drop = $lines | enumerate
        | where {|l| ($l.item | str starts-with "# homelab") and ($keep == "" or ($lines | get --optional ($l.index + 1)) != $keep) }
        | each {|l|
            # a comment cut from its Server line takes nothing of what follows it but the blank
            let server = $lines | get --optional ($l.index + 1) | default "" | str starts-with "Server"
            let entry = if $server { [$l.index ($l.index + 1)] } else { [$l.index] }
            let next = ($entry | last) + 1
            $entry ++ (if ($lines | get --optional $next) == "" { [$next] } else { [] })
        }
        | flatten

    let kept = $lines | enumerate | where index not-in $drop | get item
    assert ($keep == "" or $keep not-in $lines or $keep in $kept) $"homelab-drop: the entry to keep went: ($keep)"
    let entries = $lines | where { str starts-with "# homelab" } | length
    assert (($lines | length) - ($kept | length) <= $entries * $HOMELAB_ENTRY_LINES) "homelab-drop: more than the homelab entries went"
    $kept
}

# Puts line first when its mirror is reachable and drops every other homelab entry; an empty line drops them all.
def homelab-place [line: string]: nothing -> nothing {
    # homelab-drop finds an entry by this start alone
    assert ($HOMELAB_COMMENT | str starts-with "# homelab") "homelab-place: an entry placed now is never dropped again"
    let current = open --raw $MIRRORLIST | lines
    let kept = homelab-drop $current $line
    let missing = $line != "" and $line not-in $kept and (homelab-reachable $line)
    let placed = if $missing { [$HOMELAB_COMMENT $line ""] ++ $kept } else { $kept }

    if $placed != $current { mirrorlist-swap $placed }
}

def main [mode: string, line: string = ""]: nothing -> nothing {
    assert ($MIRRORS_MIN < $MIRRORS_MAX) "mirrorlist-update: a rebuild could never reach the count it needs"
    if $mode not-in $MODES {
        print --stderr "usage: mirrorlist-update {sort|rebuild|homelab [Server=<url>]}"
        exit 2
    }

    if $line !~ '^(Server=\S+)?$' {
        error make {msg: $"mirrorlist-update: ($line | to nuon) is no Server=<url> line"}
    }

    if $env.MIRRORLIST_LOCKED? == null {
        with-env {MIRRORLIST_LOCKED: 1} { exec flock $PACMAN_DIR $SELF $mode $line }
    }

    if $mode == "homelab" {
        homelab-place $line
        return
    }

    let tmp = mktemp -d
    let ranked = try { rank $mode ($tmp | path join mirrorlist) } catch {|e| rm -rf $tmp; error make $e }
    rm -rf $tmp

    let homelab = try { open --raw $HOMELAB_FILE | str trim } catch { "" }

    # sort keeps the homelab line under the user-defined header; it is prepended again below
    let public = $ranked | where {|l|
        not ($l | str contains $USER_DEFINED) and ($homelab == "" or not ($l | str contains $homelab))
    }

    let count = $public | where ($it | str starts-with Server) | length

    if $count < $MIRRORS_MIN {
        print --stderr $"mirrorlist-update: only ($count) servers, keeping the current list"
        exit 1
    }

    # re-probed, so a network change since it was placed (away, wg0 down) does not leave pacman waiting on it
    let kept = $homelab != "" and $homelab in (open --raw $MIRRORLIST | lines) and (homelab-reachable $homelab)
    let first = if $kept { [$HOMELAB_COMMENT $homelab ""] } else { [] }

    mirrorlist-swap ($first ++ $public)
}
