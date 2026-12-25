use std/assert

# The toolchain bin dirs zsh's .zshrc and nushell's env.nu append to PATH, one list rendered into both.

# base: under $HOME; var: the env var that moves base, when one does
const SHELL_PATH = [
    [base var];
    [.cargo null]
    [.ghcup null]
    [.local/share/coursier null]
    [.local/share/go GOPATH]
    [.jai null]
]

# The append lines for shell (zsh or nu), each dir's bin in SHELL_PATH order.
export def shell-path-lines [shell: string]: nothing -> string {
    assert ($SHELL_PATH.base | all { not ($in | str starts-with "/") }) "shell-path: each dir is under $HOME"
    $SHELL_PATH | each {|d|
        match $shell {
            zsh => {
                let home = $"$HOME/($d.base)"
                let base = if $d.var == null { $home } else { $"${($d.var):-($home)}" }
                $"path+=\(\"($base)/bin\"\)"
            }
            nu => {
                let home = $"\($nu.home-dir | path join ($d.base)"
                if $d.var == null { $"($home) bin\)" } else { $"\($env.($d.var)? | default ($home)\) | path join bin\)" }
            }
            _ => { error make {msg: $"shell-path: no PATH syntax for ($shell)"} }
        }
    } | str join "\n"
}
