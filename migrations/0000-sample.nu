use std/assert

const NAME = path self | path parse | get stem

export def up []: nothing -> nothing {
    assert ($NAME =~ '^\d{4}-[a-z0-9-]+$') $"($NAME): migrate.nu passes over a file named so"
    assert ($NAME | str starts-with "0000-") $"($NAME): the sample changes nothing, a real change takes the next number"
}
