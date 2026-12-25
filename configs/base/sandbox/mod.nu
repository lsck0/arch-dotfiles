use std/assert
use module.nu *

export def link [cfg: record] {
    # sandbox-build hides what this lists
    let hidden = open --raw config/sensitive-home.txt | lines
    for dir in [.ssh .gnupg] { assert ($dir in $hidden) $"sandbox: a sandboxed build could read ~/($dir)" }
    assert ("" not-in $hidden) "sandbox: an empty line hides the whole home, the build's own dir included"
    link-commands scripts/sandbox-build.sh scripts/confine.sh
}
