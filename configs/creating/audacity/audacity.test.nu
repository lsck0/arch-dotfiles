#!/usr/bin/env -S nu --no-config-file
# The hook after audacity's exit: the palette's theme is back in its cfg, everything audacity wrote stays.

use std/assert
use checks.nu [check checks-exit sandbox-dirs]

const HOOK = path self scripts/theme-restore.nu
const THEMES = path self ../../../themes
# audacity's own cfg: settings before any section, a Theme of another section
const CFG = "PrefsVersion=1.1.1r1\n[Export]\nTheme=mine\n[GUI]\nTheme=classic\nShowSplashScreen=0\n[Module]\nmod-script-pipe=1\n"

def hook-run []: nothing -> nothing {
    assert ($env.XDG_CONFIG_HOME != ($nu.home-dir | path join .config)) "the hook would edit the live cfg"
    let run = ^nu --no-config-file $HOOK | complete
    assert equal $run.exit_code 0 $"the hook failed: ($run.stderr)"
}

def main []: nothing -> nothing {
    let root = mktemp --directory --tmpdir dot-audacity-test-XXXXXX
    let rows = try {
        with-env (sandbox-dirs $root) {
            let cfg = $env.XDG_CONFIG_HOME | path join audacity audacity.cfg
            hook-run
            assert not ($cfg | path exists) "a cfg was made: audacity takes it for a first run's and resets it"
            mkdir ($cfg | path dirname) ($env.XDG_CACHE_HOME | path join wal)
            $CFG | save $cfg
            hook-run
            let unthemed = open --raw $cfg

            let themed = [[theme want]; [atuel-light light] [void dark]] | each {|c|
                cp ($THEMES | path join $"($c.theme).json") ($env.XDG_CACHE_HOME | path join wal colors.json)
                hook-run
                check $"($c.theme)" ($CFG | str replace "Theme=classic" $"Theme=($c.want)") (open --raw $cfg)
            }
            let written = ls --long $cfg | get 0 | select inode modified
            hook-run

            [
                (check "dark before the first theme" ($CFG | str replace "Theme=classic" "Theme=dark") $unthemed)
                # else the hook, which watches the file, starts itself
                (check "a theme in place is not written again" $written (ls --long $cfg | get 0 | select inode modified))
            ] ++ $themed
        }
    } catch {|e| rm --recursive --force $root; error make $e }
    rm --recursive --force $root
    assert not ($root | path exists) $"($root) is left behind"
    checks-exit audacity.test $rows
}
