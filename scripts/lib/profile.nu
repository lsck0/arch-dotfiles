# User capabilities and identity from ~/.config/dotfiles/profile.nuon; the system layer never reads them.

use std/assert
use state.nu [dir-create SYSTEM_STATE xdg layer-system file-trim file-lines]
use options.nu [options-file-beside options-read nuon-files-without-options]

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
    assert (not (layer-system)) "profile-load: a user fact asked for by the system layer"
    let dir = xdg config dotfiles

    let file = [($env.PROFILE_FILE? | default "") ($dir | path join profile.nuon)]
        | where {|f| $f != "" and ($f | path exists) } | get --optional 0

    let raw = if $file == null { {} } else { open $file }
    let unknown = $raw | columns | where $it not-in $PROFILE_KEYS

    if ($unknown | is-not-empty) { error make {msg: $"($file): unknown keys ($unknown | str join ', ')"} }
    let caps = $raw.capabilities? | default []
    let bad = $caps | where $it not-in $PROFILE_CAPABILITIES

    if ($bad | is-not-empty) { error make {msg: $"($file): unknown capabilities ($bad | str join ', ')"} }
    let name = $raw | get --optional $PROFILE_NAME_KEY | default $PROFILE_CUSTOM
    let source = profile-source $file $name
    let options_file = if $source == null { $dir | path join options.nuon } else { options-file-beside $source }
    assert ($options_file != $file) $"profile-load: ($file) read as its own options"

    {
        file: $file
        capabilities: $caps
        name: ($raw.name? | default "")
        email: ($raw.email? | default "")
        gpg_fingerprint: ($raw.gpg_fingerprint? | default "")
        options_file: $options_file
        options: (options-read $options_file)
    }
}

# Whether the profile grants capability; an unknown capability is an error.
export def profile-has [capability: string]: nothing -> bool {
    if $capability not-in $PROFILE_CAPABILITIES { error make {msg: $"profile-has: unknown capability ($capability)"} }
    assert ($PROFILE_OWNER_CAPABILITY in $PROFILE_CAPABILITIES) $"profile-has: no profile may grant ($PROFILE_OWNER_CAPABILITY)"
    $capability in (profile-load).capabilities
}

# Whether an owner uses this machine; the system layer reads no profile, so it asks the owners file instead.
export def profile-owner []: nothing -> bool {
    if not (layer-system) { return (profile-has $PROFILE_OWNER_CAPABILITY) }
    assert ($PROFILE_OWNERS_FILE | str starts-with $"($SYSTEM_STATE)/") $"profile-owner: ($PROFILE_OWNERS_FILE) is not in root's state dir"
    (file-trim $PROFILE_OWNERS_FILE) != ""
}

# The repo profile file behind the loaded one: a profiles/<name>.nuon itself, else the one its copy names; null for custom.
def profile-source [file: any, name: string]: nothing -> any {
    if $file != null and ($file | path dirname | path basename) == "profiles" { return $file }
    if $name == $PROFILE_CUSTOM { return null }
    assert ($name !~ '/') $"profile-source: ($name) is a path, not a profile's name"
    let source = profile-file $REPO $name

    if not ($source | path exists) { error make {msg: $"($file): profile ($name) has no ($source)"} }
    $source
}

# The names of the repo's profiles (profiles/*.nuon, the options files left out), sorted; custom is none of them.
export def profile-names [repo: path]: nothing -> list<string> {
    let names = nuon-files-without-options ($repo | path join profiles) | each { path parse | get stem }
    assert ($PROFILE_CUSTOM not-in $names) $"profile-names: ($PROFILE_CUSTOM) means no profile, profiles/ holds one"
    $names
}

# The file of the repo's profile name, "" for custom.
export def profile-file [repo: path, name: string]: nothing -> string {
    assert ($name !~ '/|^$') $"profile-file: '($name)' is no profile's name"
    if $name == $PROFILE_CUSTOM { "" } else { $repo | path join profiles $"($name).nuon" }
}

# The live copy of the repo profile name's file, naming it so profile-load finds its options file.
export def profile-copy [repo: path, name: string]: nothing -> string {
    assert ($name != $PROFILE_CUSTOM) $"profile-copy: ($PROFILE_CUSTOM) has no file to copy"
    let copy = open (profile-file $repo $name) | upsert $PROFILE_NAME_KEY $name | to nuon --indent 4 | $"($in)\n"
    # without its name the copy loses its option values
    assert (($copy | from nuon | get --optional $PROFILE_NAME_KEY) == $name) $"profile-copy: the copy does not name ($name)"
    $copy
}

# The capabilities a profile file grants; "" (custom) grants none.
export def profile-file-capabilities [file: string]: nothing -> list<string> {
    assert ($file == "" or ($file | str ends-with ".nuon")) $"profile-file-capabilities: ($file) is no profile"
    if $file == "" { [] } else { open $file | get --optional capabilities | default [] }
}

# Records login in the owners file under root ("" for this system, the target's mount while installing) where its
# profile's capabilities make it an owner.
export def profile-owner-grant [login: string, capabilities: list<string>, root: string = ""]: nothing -> nothing {
    assert ($login =~ '^[a-z_][a-z0-9_-]*\$?$') $"profile-owner-grant: '($login)' is no login"
    assert ($root == "" or ($root | str starts-with "/")) $"profile-owner-grant: ($root) depends on the working directory"
    if $PROFILE_OWNER_CAPABILITY not-in $capabilities { return }
    let owners = $"($root)($PROFILE_OWNERS_FILE)"
    dir-create ($owners | path dirname)
    let have = file-lines $owners
    if $login not-in $have { $"($login)\n" | save --append $owners }
    assert ($login in (file-lines $owners)) $"profile-owner-grant: ($login) did not reach ($owners)"
}
