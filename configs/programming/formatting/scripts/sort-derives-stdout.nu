#!/usr/bin/env -S nu --no-config-file --stdin

use std/assert

const DERIVE_ORDER = "Debug,Default,Clone,Copy,PartialEq,Eq,PartialOrd,Ord,Hash,Serialize,Deserialize,..."

# Filter stdin to stdout: reorder a Rust file's #[derive(...)] lists into canonical order.
def main []: string -> nothing {
    let source = $in
    let order = $DERIVE_ORDER | split row ","
    assert equal ($order | last) "..." "sort-derives: the order has no place for the derives it does not list"
    assert equal ($order | uniq) $order "sort-derives: a derive is listed twice"
    let tmp = mktemp --tmpdir --suffix .rs

    $source | save --force $tmp

    try {
        ^cargo sort-derives --path $tmp --order $DERIVE_ORDER
        print --no-newline (open --raw $tmp)
    } finally { rm --force $tmp }
}
