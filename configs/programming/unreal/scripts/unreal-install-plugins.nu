#!/usr/bin/env -S nu --no-config-file

const REPO = path self | path expand | path dirname --num-levels 5
use std/assert
use ($REPO | path join scripts lib state.nu) [file-trim xdg]
use ($REPO | path join configs core nas scripts vendor.nu) [nas-vendor-dir nas-vendor-newest]

const PLUGINS = [Bridge Fab]

def main []: nothing -> nothing {
    let engine = xdg data unreal-engine
    let stamps = xdg state unreal-plugins
    assert (not ($stamps | str starts-with $"($engine)/")) $"unreal-install-plugins: an engine update deletes the stamps in ($stamps)"
    assert ($PLUGINS | all { $in =~ '^\w+$' }) $"unreal-install-plugins: a name the zip glob would expand: ($PLUGINS | str join ' ')"

    if not ($engine | path exists) { return }
    let vendor = nas-vendor-dir
    if $vendor == null { print --stderr "unreal: the NAS vendor dir is not reachable, plugins unchanged"; return }
    mkdir $stamps

    for plugin in $PLUGINS {
        let zip = nas-vendor-newest $vendor $"Linux_($plugin)_*.zip"
        if $zip == null { continue }
        let stamp = $stamps | path join $plugin
        if (file-trim $stamp) == ($zip | path basename) and ($engine | path join Engine Plugins $plugin | path exists) { continue }
        print --stderr $"unreal: installing ($plugin) from ($zip | path basename)"
        ^unzip -oq $zip -d $engine

        $"($zip | path basename)\n" | save --force $stamp
    }
}
