#!/usr/bin/env -S nu --no-config-file
# plasma-host.sh against a stub host: skipped without a display or under a headless parent, run with a display.

use std/assert

const SCRIPT = path self scripts/plasma-host.sh

def host-run [dir: path, env_extra: record, ...parent: string]: nothing -> bool {
    let marker = $dir | path join ran
    rm --force $marker

    # sh forks the script (the trailing true keeps it from exec'ing it), so its parent's argv is sh's
    let run = with-env $env_extra { ^sh -c '"$1"; true' sh ($dir | path join host.sh) ...$parent | complete }
    assert equal $run.exit_code 0 $"plasma-host.test: exit ($run.exit_code): ($run.stderr)"

    $marker | path exists
}

def main [] {
    let dir = mktemp --directory --tmpdir plasma-host-test.XXXXXX
    let stub = $dir | path join stub.sh

    $"#!/usr/bin/bash\ntouch ($dir | path join ran)\n" | save $stub
    open --raw $SCRIPT | str replace "@HOST@" $stub | save ($dir | path join host.sh)
    ^chmod +x $stub ($dir | path join host.sh)

    let bare = {QT_QPA_PLATFORM: "", WAYLAND_DISPLAY: "", DISPLAY: ""}

    assert (not (host-run $dir $bare)) "plasma-host.test: ran without a display"
    assert (host-run $dir ($bare | merge {WAYLAND_DISPLAY: wayland-1})) "plasma-host.test: skipped under wayland"
    assert (host-run $dir ($bare | merge {QT_QPA_PLATFORM: offscreen})) "plasma-host.test: skipped with a qt platform"
    assert (not (host-run $dir ($bare | merge {WAYLAND_DISPLAY: wayland-1}) "--headless")) "plasma-host.test: ran under a headless parent"

    rm --recursive --force $dir
}
