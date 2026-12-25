# Links scripts/*.nu (not mod.nu, tests) and *.sh without a .nu twin into ~/.local/bin, out of root's secure_path.

use std/assert
use module.nu *

export def link [cfg: record] {
    let nus = glob *.nu | where {|s| ($s | path basename) != "mod.nu" and not ($s | str ends-with ".test.nu") }
    let shells = glob *.sh | where {|s|
        not ($s | str ends-with ".test.sh") and not ($s | str replace --regex '\.sh$' '.nu' | path exists)
    }

    let commands = $nus ++ $shells | sort
    let names = $commands | each { path parse | get stem }
    assert (($names | uniq | length) == ($names | length)) $"scripts: two files link one command: ($names | uniq --repeated | str join ', ')"
    assert ("dot" in $names) "scripts: dot itself is not linked"
    link-commands ...$commands
}
