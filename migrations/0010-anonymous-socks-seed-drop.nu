# pentesting/proxychains no longer seeds ~/.config/anonymous-socks/config: the seed pinned every default, so a later
# default never reached the pool. A copy still holding exactly the seeded values goes; an edited one stays.
use state.nu [xdg]

const SEEDED = {
    PORT: "9061", RATE: "0", TOR_BIN: tor, POOL_SIZE: "10", CONTROL_PORT: "9161", MAX_CIRCUIT_DIRTINESS: "600"
    PERSONA: "1", PERSONA_OS: windows
}

export def up []: nothing -> nothing {
    let file = xdg config anonymous-socks config
    if not ($file | path exists) { return }
    let settings = open --raw $file | lines | each { split row "#" | first | str trim } | where $it != ""
    | parse --regex '^ANONYMOUS_SOCKS_(?<k>\w+)=(?<v>.*)$'
    | reduce --fold {} {|r, acc| $acc | upsert $r.k ($r.v | str trim --char '"') }
    if $settings == $SEEDED { rm $file }
}
