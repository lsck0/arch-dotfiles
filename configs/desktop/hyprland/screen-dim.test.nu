#!/usr/bin/env -S nu --no-config-file
# A dim records every level before it lowers one, and a restore sets them back or keeps them pending for a gone monitor.

const SCREEN_DIM = path self scripts/screen-dim.nu
const LEVEL = 70
# a setvcp logs whether the state file already held the level it is about to lose
const DDCUTIL = '#!/bin/sh
case "$*" in
    "detect --terse") printf "Display 1\n   I2C bus:  /dev/i2c-7\n   DRM connector:  card1-DP-9\n" ;;
    *getvcp*) echo "VCP 10 C 70 100" ;;
    *setvcp*)
        [ ! -e "$STUB_DIR/gone" ] || exit 1
        grep -qs "^ddc DP-9 70$" "$XDG_STATE_HOME/screen-dim" && known=saved || known=unsaved
        echo "$5 $known" >> "$STUB_DIR/calls"
        ;;
esac
'

use std/assert
use checks.nu [stubs-save]

def dim-run [work: path, action: string]: nothing -> nothing {
    let out = with-env {
        PATH: ($env.PATH | prepend ($work | path join bin)), STUB_DIR: $work, XDG_RUNTIME_DIR: $work, XDG_STATE_HOME: ($work | path join state)
    } { ^nu --no-config-file $SCREEN_DIM $action | complete }
    assert equal $out.exit_code 0 $"($action) failed: ($out.stderr)"
}

def main [] {
    let work = mktemp --directory
    let state = $work | path join state screen-dim
    let pending = $"($state)-pending"
    let calls = $work | path join calls

    try {
        # brightnessctl answers nothing: a machine's own backlight is neither read nor set
        stubs-save ($work | path join bin) {ddcutil: $DDCUTIL, brightnessctl: "#!/bin/sh\n"}

        dim-run $work dim
        assert equal (open --raw $calls | lines) ["10 saved"] "the monitor was lowered before its level was saved"
        assert equal (open --raw $state | str trim) $"ddc DP-9 ($LEVEL)"

        dim-run $work dim
        assert equal (open --raw $calls | lines | length) 1 "a second dim ran over the first one's levels"

        touch ($work | path join gone)
        dim-run $work restore
        assert equal (open --raw $pending | str trim) $"ddc DP-9 ($LEVEL)" "a gone monitor's level was dropped"
        assert (not ($state | path exists)) "the state outlived its restore"

        rm ($work | path join gone)
        dim-run $work restore
        assert equal (open --raw $calls | lines | last) $"($LEVEL) unsaved"
        assert (not ($pending | path exists)) "a restored level stayed pending"
    } catch {|e|
        rm --recursive --permanent $work
        error make {msg: $"screen-dim.test: ($e.msg)"}
    }

    rm --recursive --permanent $work
}
