#!/usr/bin/env -S nu --no-config-file

use ../scripts/boot.nu [cmdline-merge]
use std/assert

def main [] {
    let cases = [
        [name words tokens wants];
        ["a key's value replaced" [quiet lsm=x] [lsm=y] [quiet lsm=y]]
        ["a serial console kept beside tty1" [quiet "console=ttyS0,115200"] [console=tty1] [quiet "console=ttyS0,115200" console=tty1]]
        ["tty1 moved last, so it is /dev/console" [console=tty1 console=ttyS0] [console=tty1] [console=ttyS0 console=tty1]]
        ["nothing to change" [quiet console=ttyS0 console=tty1] [quiet console=tty1] [quiet console=ttyS0 console=tty1]]
    ]

    for c in $cases {
        let got = $c.words | cmdline-merge $c.tokens
        assert equal $got $c.wants $"cmdline ($c.name): ($got | to nuon), wants ($c.wants | to nuon)"
        # a second apply must find nothing to change, or every run rebuilds the boot images
        assert equal ($got | cmdline-merge $c.tokens) $got $"cmdline ($c.name): a second merge changes ($got | to nuon)"
    }
}
