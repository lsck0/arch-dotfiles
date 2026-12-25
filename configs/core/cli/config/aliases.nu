alias e = eza
alias l = eza -lh
alias la = eza -lah
alias ll = eza -lh
alias ls = eza
alias lt = eza -lah --tree
def ljournal [...args] {
    use std/assert
    let offset = date now | format date "%:z"
    assert ($offset =~ '^[+-]\d\d:\d\d$') $"ljournal: lazyjournal takes no offset ($offset)"
    assert (($offset | str substring 1..2 | into int) <= 14) $"ljournal: no zone is ($offset) off"
    lazyjournal -T $offset ...$args
}

# z and zi exist only when config.nu sources zoxide's init; an alias cannot sit under an if, so a const picks the use
module zoxide-aliases {
    export alias cd = z
    export alias cdi = zi
}

const ZOXIDE_ALIASES = if ($nu.cache-dir | path join zoxide.nu | path exists) { "zoxide-aliases" }
use $ZOXIDE_ALIASES *
