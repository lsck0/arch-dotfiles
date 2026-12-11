# User capabilities and identity from ~/.config/dotfiles/profile.nuon; the system layer never reads them.

use state.nu [SYSTEM_STATE xdg]

const PROFILE_KEYS = [capabilities name email gpg_fingerprint]
export const PROFILE_CAPABILITIES = [secrets]
# the capability that makes a login an owner
const PROFILE_OWNER_CAPABILITY = "secrets"
# the answer for no profile: no file under profiles/, no capability
export const PROFILE_CUSTOM = "custom"
const PROFILE_OWNERS_FILE = $SYSTEM_STATE | path join owners

# The profile (PROFILE_FILE first) with its option values; unknown keys or capabilities and root are errors.
export def profile-load []: nothing -> record {
    if (is-admin) { error make {msg: "the system layer never reads a user fact"} }
    let dir = xdg config dotfiles

    let file = [($env.PROFILE_FILE? | default "") ($dir | path join profile.nuon)]
        | where {|f| $f != "" and ($f | path exists) } | get --optional 0

    let raw = if $file == null { {} } else { open $file }
    let unknown = $raw | columns | where $it not-in $PROFILE_KEYS

    if ($unknown | is-not-empty) { error make {msg: $"($file): unknown keys ($unknown | str join ', ')"} }
    let caps = $raw.capabilities? | default []
    let bad = $caps | where $it not-in $PROFILE_CAPABILITIES

    if ($bad | is-not-empty) { error make {msg: $"($file): unknown capabilities ($bad | str join ', ')"} }
    let options_file = $dir | path join options.nuon

    {
        file: $file
        capabilities: $caps
        name: ($raw.name? | default "")
        email: ($raw.email? | default "")
        gpg_fingerprint: ($raw.gpg_fingerprint? | default "")
        options_file: $options_file
        options: (if ($options_file | path exists) { open $options_file } else { {} })
    }
}

# Whether the profile grants capability; an unknown capability is an error.
export def profile-has [capability: string]: nothing -> bool {
    if $capability not-in $PROFILE_CAPABILITIES { error make {msg: $"profile-has: unknown capability ($capability)"} }
    $capability in (profile-load).capabilities
}

# Whether an owner uses this machine; the system layer reads no profile, so it asks the owners file instead.
export def profile-owner []: nothing -> bool {
    if not (is-admin) and $env.DOT_LAYER? != "system" { return (profile-has $PROFILE_OWNER_CAPABILITY) }
    (try { open --raw $PROFILE_OWNERS_FILE } catch { "" } | str trim) != ""
}

# Records login as an owner in the owners file under root ("" for this system, the target's mount while installing).
export def profile-owner-add [login: string, root: string = ""]: nothing -> nothing {
    let owners = $"($root)($PROFILE_OWNERS_FILE)"
    mkdir ($owners | path dirname)
    let have = if ($owners | path exists) { open --raw $owners | lines } else { [] }
    if $login not-in $have { $"($login)\n" | save --append $owners }
}

# The names of the repo's profiles (profiles/*.nuon), sorted; custom is none of them.
export def profile-names [repo: path]: nothing -> list<string> {
    glob ($repo | path join profiles *.nuon) | each { path parse | get stem } | sort
}

# The file of the repo's profile name, "" for custom.
export def profile-file [repo: path, name: string]: nothing -> string {
    if $name == $PROFILE_CUSTOM { "" } else { $repo | path join profiles $"($name).nuon" }
}

# The capabilities a profile file grants; "" (custom) grants none.
export def profile-file-capabilities [file: string]: nothing -> list<string> {
    if $file == "" { [] } else { open $file | get --optional capabilities | default [] }
}

# Records login as an owner (under root) where its profile's capabilities make it one.
export def profile-owner-grant [login: string, capabilities: list<string>, root: string = ""]: nothing -> nothing {
    if $PROFILE_OWNER_CAPABILITY in $capabilities { profile-owner-add $login $root }
}
