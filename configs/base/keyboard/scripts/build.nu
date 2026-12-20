#!/usr/bin/env -S nu --no-config-file
# Builds the sofle choc firmware from config/sofle_choc into $XDG_CACHE_HOME/dotfiles/keyboard/sofle_choc.uf2.

use ../../../../scripts/lib/fetch.nu [fetch-git-run]
use ../../../../scripts/lib/state.nu [cache-dir]

const KEYMAP_DIR = path self ../config/sofle_choc
const QMK_URL = "https://github.com/qmk/qmk_firmware.git"
# 2026-09-26
const QMK_COMMIT = "b1aea2556040c28d58d611c8aef0082b5780bb6d"
const KEYBOARD = "sofle_choc"
const KEYMAP = "luca_sofle_choc"
const CONVERT_TO = "promicro_rp2040"

def main []: nothing -> nothing {
    let out = cache-dir keyboard
    let qmk = $out | path join qmk_firmware
    fetch-git-run $QMK_URL $QMK_COMMIT $qmk
    ^ln -sfn $KEYMAP_DIR ($qmk | path join keyboards $KEYBOARD keymaps $KEYMAP)

    with-env {QMK_HOME: $qmk} {
        ^qmk compile -e $"CONVERT_TO=($CONVERT_TO)" -e UF2=yes -kb $KEYBOARD -km $KEYMAP
    }

    let firmware = $out | path join $"($KEYBOARD).uf2"
    mv --force ($qmk | path join .build $"($KEYBOARD)_($KEYMAP)_($CONVERT_TO).uf2") $firmware
    print $firmware
}
