#!/usr/bin/env -S nu --no-config-file
# The 3D view's schemes are files openscad ships: a name it does not know silently shows its default one.

use std/assert
use mod.nu [SCHEMES]

const SHIPPED = "/usr/share/openscad/color-schemes/render"

def main []: nothing -> nothing {
    assert equal ($SCHEMES | columns | sort) ["0" "1"] "a scheme for each light flag of the palette"
    if not ($SHIPPED | path exists) { print --stderr "openscad.test: openscad is not installed, its schemes not compared"; return }
    let names = glob $"($SHIPPED)/*.json" | each { open $in | get name }
    let unknown = $SCHEMES | values | get view | where $it not-in $names
    assert ($unknown | is-empty) $"openscad ships no scheme ($unknown | str join ', '), only ($names | sort | str join ', ')"
}
