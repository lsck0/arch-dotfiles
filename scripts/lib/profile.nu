# User capabilities and identity from ~/.config/dotfiles/profile.nuon; the system layer never reads them.

use state.nu [dir-create SYSTEM_STATE xdg layer-system file-trim file-lines]
use options.nu [options-file-beside nuon-files-without-options]

const REPO = path self ../..
# the copy's key naming the profiles/<name>.nuon it was copied from; absent: custom
export const PROFILE_NAME_KEY = "profile"
const PROFILE_KEYS = [capabilities name email gpg_fingerprint $PROFILE_NAME_KEY]
export const PROFILE_CAPABILITIES = [secrets]
# the capability that makes a login an owner
const PROFILE_OWNER_CAPABILITY = "secrets"
# the answer for no profile: no file under profiles/, no capability
export const PROFILE_CUSTOM = "custom"
const PROFILE_OWNERS_FILE = $SYSTEM_STATE | path join owners

# The profile (PROFILE_FILE first) with its option values: the named profile's profiles/<name>.options.nuon, custom's
# ~/.config/dotfiles/options.nuon. Unknown keys, capabilities or profile names and root are errors.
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
    let name = if $PROFILE_NAME_KEY in ($raw | columns) { $raw | get $PROFILE_NAME_KEY } else { profile-match $raw }
    let source = profile-source $file $name
    let options_file = if $source == null { $dir | path join options.nuon } else { options-file-beside $source }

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
    if not (layer-system) { return (profile-has $PROFILE_OWNER_CAPABILITY) }
    (file-trim $PROFILE_OWNERS_FILE) != ""
}

# The repo profile file behind the loaded one: a profiles/<name>.nuon itself, else the one its copy names; null for custom.
def profile-source [file: any, name: string]: nothing -> any {
    if $file != null and ($file | path dirname | path basename) == "profiles" { return $file }
    if $name == $PROFILE_CUSTOM { return null }
    let source = profile-file $REPO $name

    if not ($source | path exists) { error make {msg: $"($file): profile ($name) has no ($source)"} }
    $source
}

# The repo profile a copy without a name key equals, else custom: a copy written before the key existed is read the
# same before and after migration 0023 names it, so an apply ahead of the migration keeps the profile's options.
export def profile-match [raw: record]: nothing -> string {
    profile-names $REPO | where {|n| (open (profile-file $REPO $n)) == $raw } | get --optional 0 | default $PROFILE_CUSTOM
}


# The names of the repo's profiles (profiles/*.nuon, the options files left out), sorted; custom is none of them.
export def profile-names [repo: path]: nothing -> list<string> {
    nuon-files-without-options ($repo | path join profiles) | each { path parse | get stem }
}

# The file of the repo's profile name, "" for custom.
export def profile-file [repo: path, name: string]: nothing -> string {
    if $name == $PROFILE_CUSTOM { "" } else { $repo | path join profiles $"($name).nuon" }
}

# The live copy of the repo profile name's file, naming it so profile-load finds its options file.
export def profile-copy [repo: path, name: string]: nothing -> string {
    open (profile-file $repo $name) | upsert $PROFILE_NAME_KEY $name | to nuon --indent 4 | $"($in)\n"
}

# The capabilities a profile file grants; "" (custom) grants none.
export def profile-file-capabilities [file: string]: nothing -> list<string> {
    if $file == "" { [] } else { open $file | get --optional capabilities | default [] }
}

# Records login in the owners file under root ("" for this system, the target's mount while installing) where its
# profile's capabilities make it an owner.
export def profile-owner-grant [login: string, capabilities: list<string>, root: string = ""]: nothing -> nothing {
    if $PROFILE_OWNER_CAPABILITY not-in $capabilities { return }
    let owners = $"($root)($PROFILE_OWNERS_FILE)"
    dir-create ($owners | path dirname)
    let have = file-lines $owners
    if $login not-in $have { $"($login)\n" | save --append $owners }
}
