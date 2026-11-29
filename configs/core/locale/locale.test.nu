#!/usr/bin/env -S nu --no-config-file
# console-keymap against kbd-model-map rows: us stays us (localectl's conversion picks us-acentos), the install's
# keymap is kept while it matches the layout, a variant picks its own row, and an unknown layout gives none.

use mod.nu [console-keymap]
use std/assert

const MAP = "# Generated
us			us	pc105+inet	-		terminate:ctrl_alt_bksp				en-US,en
de			de	pc105		-		terminate:ctrl_alt_bksp				de-DE,de-AT,de
de-latin1		de	pc105		-		terminate:ctrl_alt_bksp				-
us-acentos		us	pc105		intl		terminate:ctrl_alt_bksp				-
de-latin1-nodeadkeys	de	pc105		nodeadkeys	terminate:ctrl_alt_bksp				-
"

const CASES = [
    [name layout variant current want];
    ["us from the install" us "" us us]
    ["us without a keymap yet" us "" "" us]
    ["intl variant" us intl us us-acentos]
    ["the install's de-latin1 kept" de "" de-latin1 de-latin1]
    ["de-latin1 for a nodeadkeys variant" de nodeadkeys de-latin1 de-latin1-nodeadkeys]
    ["several layouts, the first" "de,ru" "nodeadkeys," de-latin1-nodeadkeys de-latin1-nodeadkeys]
    ["a layout change" de "" us de]
    ["unknown layout" xx "" us null]
]

def main [] {
    for t in $CASES {
        let got = console-keymap $t.layout $t.variant $t.current $MAP
        assert equal $got $t.want $"console-keymap ($t.name): got ($got | to nuon)"
    }
}
