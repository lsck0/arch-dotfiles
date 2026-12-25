use module.nu *
use ../../core/wallust/scripts/editor.nu [editor-roles]
use ../../core/wallust/scripts/palette.nu [hex-to-rgb palette-rgb readable-on rgb-to-hex]
use ../../core/wallust/scripts/font.nu [font-load]

export const meta = {reads: [desktop/hyprland], packages: {pacman: [emacs]}}

const DOOM_URL = "https://github.com/doomemacs/doomemacs.git"
const DOOM_COMMIT = "7ccac7f643ad67baa25b216717cf8617a0903c69" # committed 2026-11-06
const DOOMDIR = [config/doom/init.el config/doom/config.el config/doom/packages.el]
const FORMATTING = [clang-format prettierrc.json ruff.toml rustfmt.toml stylua.toml]
const SORT_DERIVES = "sort-derives-stdout.nu"
const THEME = "wal/doom-pywal-theme.el"
const FONT = "wal/emacs-font.el"
const LEXICAL = ";;; -*- lexical-binding: t; -*-"
const RELOAD_TIMEOUT_S = "5"
# timeout(1)'s own exit code
const TIMEOUT_EXIT = 124
# a fresh sync clones and native-compiles every package: past converge's 20min
const SYNC_TIMEOUT = 60min
# a failed sync's error ends in elisp; straight's own log in doom's run log names the remote that broke it
const DOOM_LOGS = ".local/state/logs"
const GIT_FATAL = '(?m)^\s*(fatal: .*)$'

def emacs-dir []: nothing -> path { xdg config emacs }

def doom-bin []: nothing -> path { emacs-dir | path join bin doom }

# What doom sync installs from: the pin, the module and package lists, and the Emacs that compiles them.
def sync-key []: nothing -> string {
    let emacs = ^pacman -Q emacs | complete | get stdout | str trim
    [$DOOM_COMMIT (open --raw config/doom/init.el) (open --raw config/doom/packages.el) $emacs] | str join "\n" | hash sha256
}

export def link [cfg: record] {
    let key = sync-key

    [
        (fetch-git $DOOM_URL $DOOM_COMMIT (emacs-dir))
        (files-into (xdg config doom) ...$DOOMDIR)
        (files-into (xdg config doom formatting) ...($FORMATTING | each { $"../formatting/config/($in)" }))
        (file-copy $"../formatting/scripts/($SORT_DERIVES)" (xdg config doom formatting $SORT_DERIVES) --mode 755)
        (step sync --key $key --requires (doom-bin) --network --timeout $SYNC_TIMEOUT)
    ]
}

export def theme [cfg: record, wallpaper: string] {
    let font = font-load
    # the x11 build sizes text from xwayland's 96 dpi and GDK_SCALE reaches only its gtk widgets: fold the scale in
    let size = ($font.size * (xwayland-scale-for $cfg) | math round)
    let reload = if (process-running emacs) { step theme-reload }
    let font_spec = $"\(font-spec :family ($font.mono | to json) :size ($size).0\)"
    let font_el = file-text (xdg cache $FONT) $"($LEXICAL)\n\(setq doom-font ($font_spec)\)\n" --generated
    let p = palette-load

    if $p == null { return [$font_el $reload] }
    let bg = $p.bg_conditioned | hex-to-rgb

    let accents = 1..6 | each {|i| [$"c($i)" ($p | get $"c($i)" | hex-to-rgb | readable-on $bg | rgb-to-hex --prefix "#")] }
        | into record

    let roles = palette-rgb emacs | editor-roles $bg | reject light | rename --block { $"r_($in)" }
    let shade = if $p.light == "1" { {mode: light, darken: lighten, lighten: darken} } else { {mode: dark, darken: darken, lighten: lighten} }

    let colours = $p | merge $accents | merge $roles | merge $shade | rename --block { str uppercase }

    [
        (file-render config/doom-pywal-theme.el.in (xdg cache $THEME) $colours --generated)
        $font_el
        $reload
    ]
}

# Recolours a running emacs; -a false keeps emacsclient from starting a daemon, and one without a server is skipped.
export def theme-reload []: nothing -> nothing {
    let reload = ^timeout $RELOAD_TIMEOUT_S emacsclient -a false --eval "(my/theme-reload)" o+e>| complete
    if $reload.exit_code == $TIMEOUT_EXIT or $reload.stdout =~ '\*ERROR\*' {
        log-warn $"emacs: kept its colours, exit ($reload.exit_code): ($reload.stdout | str trim)"
    }
}

# Installs the packages doom pins for this commit and the enabled modules; --force answers its prompts.
export def sync []: nothing -> nothing {
    let since = date now

    try { run-external (doom-bin) "--force" sync } catch {|e|
        let logs = glob (emacs-dir | path join $DOOM_LOGS "cli.doom.*.log") | each { ls $in | first }
            | where modified >= $since | sort-by modified

        let fatal = $logs | last 1 | each { open --raw $in.name | parse --regex $GIT_FATAL | get --optional 0.capture0 }
            | compact | get --optional 0

        if $fatal == null { error make $e } else { error make {msg: $"doom sync: ($fatal | str trim)"} }
    }
}
