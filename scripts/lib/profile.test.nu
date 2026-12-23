#!/usr/bin/env -S nu --no-config-file
# A named profile's options live beside it in profiles/, custom's in the login's config; the copy names its profile.
use options.nu [options-file-beside]
use profile.nu [PROFILE_NAME_KEY profile-load profile-names profile-file profile-copy]
use std/assert

const REPO = path self ../..
const MIGRATION = path self ../../migrations/0023-profile-options-repo.nu
const LIB_DIR = path self .

def load-under [config: path, file: string = ""]: nothing -> record {
    with-env {XDG_CONFIG_HOME: $config, PROFILE_FILE: $file} { profile-load }
}

def repo-cases [work: path] {
    let repo = $work | path join repo
    mkdir ($repo | path join profiles)
    {capabilities: [secrets]} | save ($repo | path join profiles owner.nuon)
    {"x/mod": {port: 3}} | save ($repo | path join profiles owner.options.nuon)
    {name: Guest} | save ($repo | path join profiles guest.nuon)

    assert equal (profile-names $repo) [guest owner] "names: an options file is no profile"
    let owner = load-under ($work | path join none) (profile-file $repo owner)
    assert equal $owner.options_file ($repo | path join profiles owner.options.nuon) "a repo profile's options are not beside it"
    assert equal $owner.options {"x/mod": {port: 3}} "a repo profile's options are not read"
    let guest = load-under ($work | path join none) (profile-file $repo guest)
    assert equal $guest.options {} "a repo profile without an options file has options"

    for text in ["" "\n" "# set nothing yet\n"] {
        $text | save --force ($repo | path join profiles guest.options.nuon)
        let empty = load-under ($work | path join none) (profile-file $repo guest)
        assert equal $empty.options {} $"an options file holding ($text | to nuon) has options"
    }

    let copy = profile-copy $repo owner | from nuon
    assert equal ($copy | get $PROFILE_NAME_KEY) owner "the copy does not name its profile"
    assert equal ($copy | reject $PROFILE_NAME_KEY) (open (profile-file $repo owner)) "the copy changed the profile"
}

def copy-cases [work: path] {
    let config = $work | path join config
    let dir = $config | path join dotfiles
    mkdir $dir
    let copy = $dir | path join profile.nuon
    {"x/mod": {port: 4}} | save ($dir | path join options.nuon)

    {capabilities: []} | save --force $copy
    let custom = load-under $config
    assert equal $custom.options_file ($dir | path join options.nuon) "custom does not keep the config's options file"
    assert equal $custom.options {"x/mod": {port: 4}} "custom's options are not read"

    let name = profile-names $REPO | first
    profile-copy $REPO $name | save --force $copy
    let named = load-under $config
    let want = options-file-beside (profile-file $REPO $name)
    assert equal $named.options_file $want "a named copy does not read its repo options file"
    assert equal $named.options (if ($want | path exists) { open $want } else { {} }) "a named copy read the config's options"

    {$PROFILE_NAME_KEY: gone} | save --force $copy
    let failed = try { load-under $config | ignore; false } catch { true }
    assert $failed "a copy naming no repo profile fell back"
}

# The migration's stderr; a failed run fails the test.
def migration-run [config: path]: nothing -> string {
    let ran = with-env {XDG_CONFIG_HOME: $config} { ^$nu.current-exe --no-config-file -I $LIB_DIR -c $"use ($MIGRATION | to nuon) [up]; up" | complete }
    assert equal $ran.exit_code 0 $"migration failed: ($ran.stderr)"
    $ran.stderr
}

def migration-cases [work: path] {
    let config = $work | path join migrate
    let dir = $config | path join dotfiles
    mkdir $dir
    let copy = $dir | path join profile.nuon
    let old = $dir | path join options.nuon
    let name = profile-names $REPO | first
    let options_file = options-file-beside (profile-file $REPO $name)
    let kept = if ($options_file | path exists) { open $options_file } else { {} }

    open (profile-file $REPO $name) | save $copy
    $kept | save $old
    assert equal (migration-run $config) "" "migration: a moved options file warned"
    assert equal (open $copy | get --optional $PROFILE_NAME_KEY) $name "migration: an old copy is not named"
    assert not ($old | path exists) "migration: an options file the repo holds stays"

    open (profile-file $REPO $name) | save --force $copy
    {"x/mod": {port: 5}} | save $old
    let warned = migration-run $config
    assert ($old | path exists) "migration: an options file with values the repo lacks went"
    assert ($warned | str contains $old) "migration: an unread options file was kept without a warning"

    {capabilities: [], name: Someone} | save --force $copy
    migration-run $config | ignore
    assert equal (open $copy | get --optional $PROFILE_NAME_KEY) null "migration: a copy of no repo profile got a name"
}

def main []: nothing -> nothing {
    let work = mktemp --directory --tmpdir dot-profile-test-XXXXXX

    let outcome = try {
        with-env {DOT_LAYER: user, DOT_RUN_ID: "", DOT_RUN_FILE: "", FAILURES_FILE: "", XDG_STATE_HOME: ($work | path join state)} {
            repo-cases $work
            copy-cases $work
            migration-cases $work
        }
        null
    } catch {|e| $e }

    rm --recursive --force $work
    if $outcome != null { error make $outcome }
}
