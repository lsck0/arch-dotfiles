# socials/desktop is gone: its tms bookmark and herdr allow would keep a dead "desktop" entry in both pickers
use state.nu [xdg save-atomic]

const REPO = path self ..

export def up []: nothing -> nothing {
    let dir = $REPO | path expand | path join configs socials desktop
    if (which tms | is-not-empty) { ^tms bookmark --delete $dir | complete | ignore }
    let trust = xdg state herdr create-allowed
    if ($trust | path exists) {
        open --raw $trust | lines | where { not ($in | str ends-with $"  ($dir)/.herdr-create") } | str join "\n"
        | $"($in)\n" | save-atomic $trust
    }
}
