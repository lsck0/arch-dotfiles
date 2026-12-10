# The dispatcher tests' scratch copy: a dispatcher run with its own paths and every program it calls stubbed.

use std/assert

const SCRIPTS = path self ../scripts

# The dispatcher script and its lib copied into dir, every moved path and /sys/class/net/<iface> under dir/root, and
# a stub in dir/bin per name of stubs that logs its argv to dir/calls before running its body; returns the copy.
export def dispatcher-stage [dir: path, script: string, iface: string, moved: list<string>, stubs: record]: nothing -> path {
    let root = $dir | path join root
    let sources = [$script lib/dispatch.nu] | each {|f| {file: $f, text: (open --raw ($SCRIPTS | path join $f))} }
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
    let bin = $dir | path join bin
    mkdir $bin
    for stub in ($stubs | transpose name body) {
        $"#!/bin/sh\necho \"($stub.name) $*\" >> \"($dir)/calls\"\n($stub.body)\n" | save ($bin | path join $stub.name)
        chmod +x ($bin | path join $stub.name)
    }
    $copy | path join $script
}

# The lines the stubs logged into dir/calls.
export def dispatcher-calls [dir: path]: nothing -> list<string> {
    let calls = $dir | path join calls
    if ($calls | path exists) { open --raw $calls | lines } else { [] }
}
