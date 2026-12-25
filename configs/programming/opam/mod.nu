use std/assert
use module.nu *

export const meta = {deps: [core/zsh], packages: {pacman: [opam]}}

const SWITCH = "default"
# 2026-12-05, the newest releases that build together on this compiler; bump deliberately
const COMPILER = "ocaml-base-compiler.5.5.2"
const PACKAGES = [dune.3.25.0 ocaml-lsp-server.1.28.1 ocamlformat.0.30.0]
# ocaml-lsp-server and ocamlformat compile with their dependencies
const BUILD_TIMEOUT = 60min

# The switch as opam env sets it, for the session (environment.d, which zshenv sources too): nvim or a build from a
# launcher or tmux sees what an interactive zsh gets through opam-init's variables.sh. Its bin goes first: pacman's
# ocaml (pulled in by ocaml-compiler-libs) also has an ocamlc, and dune asks the first one where the libraries are.
def switch-env [prefix: path]: nothing -> string {
    assert ($prefix | str starts-with "/") $"opam: PATH would hold the relative ($prefix)"
    assert (not ($prefix | str contains ":")) $"opam: PATH splits ($prefix) at its colon"
    [
        $"OPAM_SWITCH_PREFIX=($prefix)"
        $"OCAML_TOPLEVEL_PATH=($prefix)/lib/toplevel"
        $"PATH=($prefix)/bin:${PATH}"
        # ;; after every multi-line top-level let, the closest ocamlformat gets to always; the variable outranks a
        # project's .ocamlformat, so it holds in every repo
        "OCAMLFORMAT=let-binding-spacing=double-semicolon"
    ] | str join "\n" | $in + "\n"
}

export def link [cfg: record] {
    # base/xdg links ~/.opam here, and opam checks OPAM_SWITCH_PREFIX against its root's resolved path
    let root = $env.OPAMROOT? | default (xdg data opam)
    let config = $root | path join config
    let switch_config = $root | path join $SWITCH .opam-switch switch-config
    # opam keeps one directory per installed package version: a bump has no matching one yet, so the install runs
    let installed = $root | path join $SWITCH .opam-switch packages
    let compiler = $installed | path join $COMPILER
    let names = $PACKAGES | each { split row "." | first }
    assert equal ($names | uniq) $names "opam: a package is pinned twice, each run would move it back"
    assert ([$COMPILER ...$PACKAGES] | all { $in =~ '^[a-z-]+\.\d+\.\d+\.\d+$' }) $"opam: a floating version: ($COMPILER) ($PACKAGES | str join ' ')"
    # opam reads a name with a slash or a dot in front as a switch local to a directory
    assert ($SWITCH =~ '^[a-z]') $"opam: ($SWITCH) names a local switch"
    assert ("opam" in $meta.packages.pacman) "opam: every step runs an opam this module does not install"

    [
        (file-text (xdg config environment.d opam.conf) (switch-env ($root | path join $SWITCH)))
        (exec opam-init [opam init --bare --no-setup] --creates $config --network)
        (exec opam-switch [fence opam switch create $SWITCH $COMPILER -y] --creates $switch_config
            --requires $config --network --timeout $BUILD_TIMEOUT)
        # the switch outlives a COMPILER bump: its invariant follows the pin, so an install never moves the compiler
        (exec opam-invariant [opam switch set-invariant --switch $SWITCH -y $COMPILER] --key $COMPILER
            --requires $switch_config)
        (exec $"opam-install ($COMPILER)" [fence opam install --switch $SWITCH -y $COMPILER] --creates $compiler
            --requires $switch_config --network --timeout $BUILD_TIMEOUT)
        ($PACKAGES | each {|p|
            # named by its version: a bump orphans the old install, whose undo removes only that pinned version
            (exec $"opam-install ($p)" [fence opam install --switch $SWITCH -y $p] --creates ($installed | path join $p)
                --undo [opam remove --switch $SWITCH -y $p] --requires $compiler --network --timeout $BUILD_TIMEOUT)
        })
    ]
}

# the repository index only: an upgrade would move the pinned packages
export def update [cfg: record]: nothing -> nothing {
    ^opam update
}
