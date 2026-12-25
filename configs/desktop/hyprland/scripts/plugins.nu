#!/usr/bin/env -S nu --no-config-file
# Plugins built as the user against hyprland's headers (hyprpm needs root); hyprpm.toml maps commits.

use std/assert
use ../../../../scripts/lib/proc.nu [notify]
use ../../../../scripts/lib/state.nu [xdg]
use reload.nu [hyprland-reload]

const PLUGINS = [
    {
        name: "dynamic-cursors"
        url: "https://github.com/virtcode/hypr-dynamic-cursors"
        commit: "2a8d0b735328d874a78ca93b2f201649f712a74a" # committed 2026-10-05
        dir: ""
        output: "out/dynamic-cursors.so"
    }
]
# the order and names of PluginAPI.hpp's abi string
const ABI_LIBS = [[aq AQUAMARINE] [hu HYPRUTILS] [hg HYPRGRAPHICS] [hc HYPRCURSOR] [hlg HYPRLANG]]
const VERSION_H = "/usr/include/hyprland/src/version.h"
const SELF = path self

def cache-dir []: nothing -> path { xdg cache hypr-plugins }

# Installed hyprland ABI: the commit plus its libraries' major.minor (PluginAPI.hpp), so a hyprgraphics bump changes it.
def abi-installed []: nothing -> string {
    assert equal ($ABI_LIBS | flatten | uniq) ($ABI_LIBS | flatten) "plugins: a library twice in the abi, which then matches no hyprland"
    assert ($ABI_LIBS | all { $in.1 =~ '^[A-Z]+$' }) $"plugins: version.h defines none of ($ABI_LIBS)"
    try {
        let defs = open --raw $VERSION_H | parse --regex '#define (?<k>[A-Z_]+)\s+"(?<v>[^"]*)"' | transpose --header-row --as-record
        let minor = {|v| $v | split row "." | first 2 | str join "." }

        let libs = $ABI_LIBS | each {|l| $"_($l.0)_(do $minor ($defs | get $"($l.1)_VERSION"))" } | str join

        $"($defs.GIT_COMMIT_HASH)($libs)"
    } catch { "" }
}

def abi-commit [abi: string]: nothing -> string {
    assert ($abi != "") "plugins: no hyprland to take the commit of"
    $abi | split row "_" | first
}

def so-path [name: string, hyprland: string]: nothing -> path {
    assert ($name != "" and $name !~ "/") $"plugins: ($name) names no file"
    assert ($hyprland != "") $"plugins: ($name) for no hyprland at all, one build would serve every version"
    let so = xdg data hypr-plugins $"($name)-($hyprland).so"
    assert ($so | str starts-with "/") $"plugins: hyprctl resolves ($so) in the compositor's directory"
    $so
}

# The plugin commit the checked-out map names for this hyprland, null when it has none.
def plugin-commit [src: path, hyprland: string]: nothing -> any {
    assert ($hyprland !~ "_") $"plugins: the map holds commits, not the abi ($hyprland)"
    let pins = open --raw ($src | path join hyprpm.toml) | parse --regex '\["(?<h>[0-9a-f]{40})",\s*"(?<p>[0-9a-f]{40})"\]'
    let commit = $pins | where h == $hyprland | get --optional 0.p
    assert ($commit != $hyprland) $"plugins: hyprland's commit ($hyprland) read as the plugin's"
    $commit
}

# Checks out a commit, fetching first when the clone lacks it (a pin or map entry newer than the last fetch).
def commit-checkout [src: path, commit: string]: nothing -> nothing {
    assert ($commit =~ '^[0-9a-f]{40}$') $"plugins: ($commit) is no full commit, a branch would move"
    # --force drops every local change of the repository git finds there
    assert equal ($src | path dirname) (cache-dir) $"plugins: ($src) is no checkout of the cache"
    if (do { ^git -C $src cat-file -e $"($commit)^{commit}" } | complete).exit_code != 0 { ^git -C $src fetch --quiet origin }
    ^git -C $src checkout --quiet --force $commit
    assert equal (^git -C $src rev-parse HEAD | str trim) $commit $"plugins: ($src) is on another commit"
}

def build [plugin: record, hyprland: string]: nothing -> nothing {
    assert ($PLUGINS | any { $in == $plugin }) $"plugins: ($plugin | to nuon) is no pinned plugin"
    assert ($plugin.name =~ '^[a-z-]+$') $"plugins: the glob for old builds cannot hold ($plugin.name)"
    assert ($plugin.url | str starts-with "https://") $"plugins: ($plugin.name) comes over ($plugin.url)"
    assert ($plugin.output =~ '^[^/].*\.so$') $"plugins: ($plugin.name) builds ($plugin.output), no plugin inside its checkout"
    assert (".." not-in ($plugin.dir | path split)) $"plugins: ($plugin.name) builds outside its checkout: ($plugin.dir)"
    let so = so-path $plugin.name $hyprland
    let jobs = sys cpu | length
    assert ($jobs > 0) "plugins: make refuses -j0"

    let src = cache-dir | path join $plugin.name
    if not ($src | path join .git | path exists) { ^git clone --quiet $plugin.url $src }
    commit-checkout $src $plugin.commit

    # a hyprland the map lacks builds at the pinned commit (hyprpm's rule); a broken pairing fails make, not the load
    let mapped = plugin-commit $src (abi-commit $hyprland)

    if $mapped == null {
        print --stderr $"($plugin.name): no map entry for hyprland (abi-commit $hyprland), built at the pinned commit"
    }

    commit-checkout $src ($mapped | default $plugin.commit)

    let dir = $src | path join $plugin.dir
    assert ($dir | str starts-with $src) $"plugins: make clean in ($dir), outside ($src)"
    do { cd $dir; ^make clean } | complete | ignore
    let made = do { cd $dir; ^make $"-j($jobs)" all } | complete
    if $made.exit_code != 0 { error make {msg: $"($plugin.name) did not build:\n($made.stderr | lines | last 20 | str join "\n")"} }

    let out = $so | path dirname
    assert ($out != (cache-dir)) $"plugins: builds would land among the checkouts in ($out)"
    mkdir $out
    cp ($src | path join $plugin.output) $so
    assert equal (ls $so).0.size (ls ($src | path join $plugin.output)).0.size $"plugins: ($so) is cut short"
    # builds for other hyprland ABIs are dead after the upgrade
    glob ($out | path join $"($plugin.name)-*.so") | where $it != $so | each { rm $in } | ignore
    assert ($so | path exists) $"plugins: the cleanup took ($so) along"
}

def plugins-missing-for [hyprland: string]: nothing -> list<record> {
    assert equal ($PLUGINS.name | uniq) $PLUGINS.name $"plugins: two plugins share a build: ($PLUGINS.name)"
    assert equal ($PLUGINS.url | uniq) $PLUGINS.url $"plugins: one repository twice, two checkouts of it: ($PLUGINS.url)"
    $PLUGINS | where {|p| not (so-path $p.name $hyprland | path exists) }
}

# The plugins the installed hyprland has no build of; building them downloads.
export def plugins-missing []: nothing -> list<string> {
    let hyprland = abi-installed
    if $hyprland == "" { return [] }
    plugins-missing-for $hyprland | get name
}

# Builds what the installed hyprland lacks; false when a build failed.
def plugins-build [hyprland: string]: nothing -> bool {
    assert ($env.PLUGINS_LOCKED? != null) "plugins: a build outside the lock shares its checkout with another run"
    let builds = plugins-missing-for $hyprland | each {|p|
        let status = try { build $p $hyprland; "built" } catch {|e| print --stderr $e.msg; "failed" }
        {name: $p.name, status: $status}
    }

    let failed = $builds | where status == failed
    assert equal (plugins-missing-for $hyprland | get name) $failed.name "plugins: what is missing now is not what failed"
    if ($failed | is-not-empty) {
        notify hyprland "Hyprland plugins did not build" ($failed | get name | str join ", ") | ignore
    }

    $failed | is-empty
}

# The built plugins the running hyprland has not loaded, none when it is not the installed one.
def plugins-unloaded-for [hyprland: string]: nothing -> list<record> {
    let running = try { ^hyprctl version -j | from json | get abiHash } catch { "" }
    if $hyprland == "" or $running != $hyprland { return [] }
    let nested = $PLUGINS.name | where {|name| $PLUGINS.name | any {|other| $other != $name and ($other | str contains $name) } }
    assert equal $nested [] "plugins: one name inside another reads as loaded with it"
    let listed = ^hyprctl plugin list | complete | get stdout
    $PLUGINS | where {|p| (so-path $p.name $hyprland | path exists) and not ($listed | str contains $p.name) }
}

export def plugins-unloaded []: nothing -> list<string> {
    plugins-unloaded-for (abi-installed) | get name
}

# Loads the built plugins into the running hyprland when it is the installed one; local, no download.
def plugins-load [hyprland: string]: nothing -> nothing {
    assert ($env.PLUGINS_LOCKED? != null) "plugins: a load outside the lock can meet a build being replaced"
    assert ($hyprland != "") "plugins: nothing to load without an installed hyprland"
    let results = plugins-unloaded-for $hyprland
        | each {|p| {name: $p.name, exit_code: (^hyprctl plugin load (so-path $p.name $hyprland) | complete | get exit_code)} }

    let loaded = $results | where exit_code == 0
    let load_failed = $results | where exit_code != 0

    if ($load_failed | is-not-empty) {
        notify hyprland "Hyprland plugins did not load" ($load_failed | get name | str join ", ") | ignore
    }

    # plugin options are only accepted once the plugin is in, so the config is read again
    if ($loaded | is-not-empty) { hyprland-reload }
}

# Reruns the verb under one lock (login run and dot apply share checkout and output dir); true in the caller.
def relaunch-locked [verb?: string]: nothing -> bool {
    if $env.PLUGINS_LOCKED? != null { return false }
    assert ($verb in [null build load]) $"plugins: ($verb) is no verb to rerun"
    assert ("lock" not-in $PLUGINS.name) "plugins: the lock file sits where a plugin's checkout goes"
    assert equal ($SELF | path type) file $"plugins: ($SELF) is gone, the rerun has nothing to run"
    assert ($verb == null or (open --raw $SELF | str contains $'def "main ($verb)"')) $"plugins: ($SELF) lost its verb ($verb)"

    mkdir (cache-dir)
    assert equal (cache-dir | path type) dir "plugins: no cache directory for the lock"
    with-env {PLUGINS_LOCKED: "1"} { ^flock (cache-dir | path join lock) nu --no-config-file $SELF ...([$verb] | compact) }

    true
}

# Builds what the installed hyprland lacks (git and make, the network).
def "main build" []: nothing -> nothing {
    if (relaunch-locked build) { return }
    let hyprland = abi-installed
    if $hyprland != "" and not (plugins-build $hyprland) { exit 1 }
}

# Loads the built plugins into the running hyprland.
def "main load" []: nothing -> nothing {
    if (relaunch-locked load) { return }
    let hyprland = abi-installed
    if $hyprland != "" { plugins-load $hyprland }
}

# Builds what the installed hyprland lacks, then loads it into the running one when they match.
def main []: nothing -> nothing {
    if (relaunch-locked) { return }
    let hyprland = abi-installed
    if $hyprland == "" { return }

    let built = plugins-build $hyprland
    plugins-load $hyprland
    if not $built { exit 1 }
}
