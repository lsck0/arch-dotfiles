# Git, with clone recursing into submodules: no git config covers them on the initial clone.
def --wrapped git [...rest] {
    use std/assert
    let argv = if $rest.0? == "clone" { [clone --recurse-submodules ...($rest | skip 1)] } else { $rest }
    assert equal $argv.0? $rest.0? "git: another verb would run"
    assert (($argv | length) >= ($rest | length)) "git: an argument got lost"
    ^git ...$argv
}
