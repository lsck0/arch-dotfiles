# The dispatcher tests' scratch copy: a dispatcher run with its own paths and every program it calls stubbed.

use std/assert
use checks.nu [stubs-save]

const SCRIPTS = path self ../scripts
# the paths dispatch.nu re-exports, staged beside it so the copy finds it before the -I one
const NETWORK = path self ../../../../scripts/lib/network.nu

# The dispatcher script and its libs copied into dir, every moved path and /sys/class/net/<iface> under dir/root, and
# a stub in dir/bin per name of stubs that logs its argv to dir/calls before running its body; returns the copy.
export def dispatcher-stage [dir: path, script: string, iface: string, moved: list<string>, stubs: record]: nothing -> path {
    assert ($dir | str starts-with "/") $"dispatcher-stage: ($dir) is relative, the stubs log elsewhere"
    let root = $dir | path join root
    let sources = [$script lib/dispatch.nu] | each {|f| {file: $f, text: (open --raw ($SCRIPTS | path join $f))} }
        | append {file: lib/network.nu, text: (open --raw $NETWORK)}

    let staged = $moved | reduce --fold $sources {|p, acc|
        let quoted = $"\"($p)\""
        assert ($acc | any { $in.text | str contains $quoted }) $"($p) is no longer a path of the dispatcher"
        $acc | update text { str replace --all $quoted $"\"($root)($p)\"" }
    }

    let copy = $dir | path join dispatcher
    mkdir ($copy | path join lib)

    for f in $staged {
        $f.text | str replace --all "/sys/class/net/" $"($root)/sys/class/net/" | save ($copy | path join $f.file)
    }

    mkdir ($root | path join sys class net $iface device) ($root | path join run) ($root | path join etc NetworkManager)
    let logging = $stubs | items {|name, body| {$name: $"echo \"($name) $*\" >> \"($dir)/calls\"\n($body)"} } | into record
    stubs-save ($dir | path join bin) $logging --shebang "#!/bin/sh"

    let staged_script = $copy | path join $script
    # a path left out of moved would act on this machine
    let live = $staged | where file == $script | get 0.text | parse --regex '"(?<path>/(?:run|etc/pacman\.d|etc/NetworkManager)/[^"]*)"' | get path
    assert ($live | is-empty) $"($script) still names the live ($live | str join ' ')"
    assert ($staged_script | path exists) $"no ($staged_script)"
    $staged_script
}

# The lines the stubs logged into dir/calls.
export def dispatcher-calls [dir: path]: nothing -> list<string> {
    let calls = $dir | path join calls
    if ($calls | path exists) { open --raw $calls | lines } else { [] }
}
