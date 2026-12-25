use module.nu *
use std/assert

export const meta = {packages: {pacman: [starship]}}

export const options = {
    scan_timeout_ms: {
        type: int
        default: 500
        doc: "Milliseconds starship waits for a directory scan (project file detection) before giving up, starship.toml scan_timeout"
        label: "Prompt scan timeout (ms)"
        min: 1
        scope: user
    }
}

export def link [cfg: record] {
    let conf = file-render config/starship.toml (xdg config starship.toml) {SCAN_TIMEOUT_MS: $cfg.scan_timeout_ms}
    # starship starts with its defaults when the file does not parse
    let parsed = $conf.content | from toml
    assert equal $parsed.scan_timeout $cfg.scan_timeout_ms "starship: the timeout is not where starship reads it"
    assert ($parsed.format? | is-not-empty) "starship: starship.toml lost its prompt"
    $conf
}
