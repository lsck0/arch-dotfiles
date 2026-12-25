# What the apply (mod.nu) and aa share: profile, source and mode-table paths, a profile line's mode.

use std/assert

export const MARKER = "# managed by arch-dotfiles/apparmor"
# an own profile's file: never the bare name, which the apparmor package owns and aa-install's overwrite.d disables
export const OWN_SUFFIX = ".dotfiles"
export const ETC = "/etc/apparmor.d"
export const SOURCE = "/usr/share/apparmor.d"
# aa-install's mode tables: the baseline the apply writes, and the per-machine choices aa writes over it
export const BASELINE_FLAGS = "/etc/apparmor/flags.d/dotfiles.conf"
export const MANUAL_FLAGS = "/etc/apparmor/flags.d/manual.conf"
# the brace opening a profile's body, at the end of its line
const BODY_OPEN = '\s*\{\s*$'
const LOOSE_FLAG = 'flags=\([^)]*\b(complain|unconfined)\b'

# apparmor.d's profile sources, without its abstractions and tunables; none when apparmor.d is missing.
export def upstream-files [source: path = $SOURCE]: nothing -> list<path> {
    assert ($source | str starts-with "/") $"upstream-files: ($source) would be read under the caller's directory"
    glob $"($source)/**/*" --no-dir | where not ($it =~ '/(abstractions|tunables)/')
}

# A profile line with its complain/unconfined flag replaced by mode's; enforce is the absence of both.
export def profile-mode [mode: string]: string -> string {
    let line = $in
    assert ($line | str starts-with "profile ") $"profile-mode: ($line | to nuon) opens no profile"

    let bare = $line
        | str replace --regex '\s*flags=\((complain|unconfined)\)' ''
        | str replace --regex 'flags=\((complain|unconfined),' 'flags=('

    assert ($bare !~ $LOOSE_FLAG) $"profile-mode: ($bare | to nuon) keeps a flag that lifts enforcement"
    if $mode not-in [complain unconfined] { return $bare }

    let flagged = if ($bare =~ 'flags=\(') {
        $bare | str replace 'flags=(' $"flags=\(($mode),"
    } else {
        $bare | str replace --regex $BODY_OPEN $" flags=\(($mode)) {"
    }

    assert ($flagged =~ $LOOSE_FLAG) $"profile-mode: ($line | to nuon) has no place for ($mode)"
    $flagged
}

# A whole profile file with every profile line in this mode.
export def text-mode [mode: string]: string -> string {
    let source = $in | lines
    assert ($source | any { str starts-with "profile " }) $"text-mode: no profile line to set ($mode) on"

    let text = $source | each {|l| if ($l | str starts-with "profile ") { $l | profile-mode $mode } else { $l } } | to text
    assert equal ($text | lines | length) ($source | length) "text-mode: a profile gained or lost lines"
    $text
}
