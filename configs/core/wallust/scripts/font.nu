# The font as a theme input: $XDG_CACHE_HOME/wal/font.json, rendered by each module's theme verb.

use ../../../../scripts/lib/state.nu [save-atomic xdg]
use std/assert

const FILE = "wal/font.json"
const FONT_DEFAULT = {family: "Kode Mono", size: 13, ui_size: 11}
# a family without monospace glyphs takes this partner where the program needs a fixed pitch (terminals, editors)
const MONO_PARTNERS = {Tektur: "Kode Mono"}
const UI_SIZE_BASE = 10
# the roles are points; a program sized in css or logical pixels takes them times this
export const PX_PER_PT = 4 / 3

const FONT_KEYS = [family size ui_size]
def font-file []: nothing -> path { xdg cache $FILE }

def installed []: nothing -> list<string> {
    if (which fc-list | is-empty) { return [] }
    ^fc-list : family | lines | split row "," | str trim | compact --empty | uniq
}

def font-resolve []: record -> record {
    assert (($FONT_DEFAULT | columns) == $FONT_KEYS) "font: a key without a default"
    assert ($UI_SIZE_BASE > 0) "font: no base size to scale from"
    assert not ($MONO_PARTNERS | values | any { $in in $MONO_PARTNERS }) "font: a partner needs a partner itself"
    let set = $in | select --optional ...$FONT_KEYS | compact
    let font = $FONT_DEFAULT | merge $set
    let partner = $MONO_PARTNERS | get --optional $font.family
    let mono = if $partner != null and $partner in (installed) { $partner } else { $font.family }

    let resolved = $font | insert mono $mono | insert scale ($font.ui_size / $UI_SIZE_BASE | math round --precision 2)
    assert ($resolved.mono in [$font.family $partner]) $"font: mono ($resolved.mono) is neither ($font.family) nor its partner"
    assert ($resolved.scale > 0) $"font: ui_size ($font.ui_size) scales every program to nothing"
    $resolved
}

# family, size and ui_size as set, plus mono (the fixed-pitch family) and scale (ui_size over gtk's base size)
export def font-load []: nothing -> record {
    let font = try { open (font-file) } catch { {} } | font-resolve
    assert (($font.mono | str trim) != "") "font-load: terminals and editors have no family"
    $font
}

# Written resolved (mono, scale) so readers without fc-list (nvim) take it as is.
export def font-save [changes: record]: nothing -> nothing {
    let unknown = $changes | columns | where $it not-in $FONT_KEYS
    assert ($unknown | is-empty) $"font-save: ($unknown | str join ', ') would be dropped unseen"
    let file = font-file
    let set = try { open $file } catch { {} } | select --optional ...$FONT_KEYS | compact
    let font = $set | merge $changes | font-resolve
    if ($font.family | str trim) == "" { error make {msg: "font-save: a font without a family"} }
    if $font.size <= 0 { error make {msg: $"font-save: no text is ($font.size) points high"} }
    mkdir ($file | path dirname)
    $font | to json | save-atomic $file
    assert equal (open $file) $font $"font-save: ($file) does not hold what was written"
}
