#!/usr/bin/env -S nu --no-config-file
# The module's blender calls on a fake blender, and the comfy_generate add-on on a stand-in bpy: no blender is started.

use std/assert
use checks.nu [check checks-exit sandbox-dirs stubs-save]
use mod.nu [GENERATE GENERATE_ADDON blender-run generate-install]

const ADDON = path self config
const ADDON_CHECK = path self test/comfy_generate_check.py
# what generate-install calls: where extensions live, build a zip of one, unpack it, a script; each call is logged
const BLENDER = '
echo "$1 $2 $3" >> "$FAKE_LOG"
case "$*" in
    *EXTENSIONS*) echo "Blender 5.3.1"; echo "EXT=$FAKE_EXTENSIONS" ;;
    "-c extension build"*) tar --create --file "$7" --directory "$5" . ;;
    "-c extension install-file"*)
        to="$FAKE_EXTENSIONS/$5/comfy_generate"
        mkdir -p "$to"
        tar --extract --file "$6" --directory "$to"
        ;;
    *fail*) echo "Error: the script failed"; echo "[ALSOFT] (EE) no sound" >&2; exit 1 ;;
esac'

def error-of [args: list<string>]: nothing -> string {
    assert ($args | is-not-empty) "blender without arguments opens its window"
    let said = try { blender-run $args; "" } catch {|e| $e.msg }
    assert ("ALSOFT" not-in $said) $"openal's noise hides blender's error: ($said)"
    $said
}

def install-rows [root: path]: nothing -> list<record> {
    let log = $root | path join log
    let extensions = $root | path join extensions
    let env_fake = {PATH: ($env.PATH | prepend ($root | path join bin)), FAKE_LOG: $log, FAKE_EXTENSIONS: $extensions}
    stubs-save ($root | path join bin) {blender: $BLENDER} --shebang "#!/bin/sh"

    with-env $env_fake {
        assert (which blender | get 0.path | str starts-with $root) "the real blender would run"
        generate-install
        let first = open --raw $log | lines | where $it starts-with "-c"
        let installed = $extensions | path join user_default $GENERATE
        assert ($installed | path join blender_manifest.toml | path exists) "the extension was not installed"
        generate-install
        let second = open --raw $log | lines | where $it starts-with "-c"
        assert equal $GENERATE_ADDON $"bl_ext.user_default.($GENERATE)" "the add-on enabled is not the one installed"

        [
            (check "built, then installed" ["-c extension build" "-c extension install-file"] $first)
            (check "the same files are not installed again" $first $second)
            (check "blender's error, not openal's" "blender -b --python-exit-code 1 exited 1: Error: the script failed" (
                error-of [-b --python-exit-code "1" --python fail.py]
            ))
            (check "a window is refused" true ((error-of [--factory-startup]) =~ "a window opens"))
            (check "a script whose failure exits 0 is refused" true ((error-of [-b --python x.py]) =~ "exits 0"))
            (check "an exit code after its script is refused" true (
                (error-of [-b --python x.py --python-exit-code "1"]) =~ "after the script"
            ))
        ]
    }
}

def main []: nothing -> nothing {
    let root = mktemp --directory --tmpdir dot-blender-test-XXXXXX
    let rows = try {
        with-env (sandbox-dirs $root) {
            let rows = install-rows $root
            let addon = with-env {PYTHONDONTWRITEBYTECODE: "1"} { ^python3 $ADDON_CHECK $ADDON $root | complete }
            $rows | append (check "comfy_generate" "" $addon.stderr)
        }
    } catch {|e| rm --recursive --force $root; error make $e }
    rm --recursive --force $root
    assert not ($root | path exists) $"($root) is left behind"
    checks-exit blender.test $rows
}
