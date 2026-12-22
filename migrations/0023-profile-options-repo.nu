# A profile's options moved from ~/.config/dotfiles/options.nuon into profiles/<name>.options.nuon, found through the
# copy's profile key: an old copy equal to one repo profile gets that name. The old options file goes where the repo's
# holds each of its values; else it stays, unread, and the run warns with the keys that differ.
use state.nu [xdg save-atomic]
use log.nu [log-warn]
use options.nu [options-file-beside]
use profile.nu [
    PROFILE_CUSTOM PROFILE_NAME_KEY profile-match profile-names profile-file profile-copy
]

const REPO = path self ..

export def up []: nothing -> nothing {
    let copy = xdg config dotfiles profile.nuon
    if not ($copy | path exists) { return }
    let raw = open $copy
    if $PROFILE_NAME_KEY in ($raw | columns) { return }
    let name = profile-match $raw

    if $name == $PROFILE_CUSTOM {
        # a copy taken before its profile last changed matches none: name the likely one instead of staying silent
        let email = $raw.email? | default ""
        let like = profile-names $REPO
            | where {|n| $email != "" and (open (profile-file $REPO $n) | get --optional email) == $email }

        if ($like | is-not-empty) {
            let hint = $"add `($PROFILE_NAME_KEY): ($like.0)` to it for that profile's options"
            log-warn $"($copy) differs from profiles/($like.0).nuon, so it reads as custom: ($hint)"
        }
        return
    }
    profile-copy $REPO $name | save-atomic $copy
    let old = xdg config dotfiles options.nuon

    if not ($old | path exists) { return }
    let options_file = options-file-beside (profile-file $REPO $name)
    let kept = if ($options_file | path exists) { open $options_file } else { {} }

    let differing = open $old | items {|id, opts|
        $opts | items {|key, value|
            if ($kept | get --optional $id | get --optional $key) == $value { null } else { $"($id).($key)" }
        }
    } | flatten | compact

    if ($differing | is-empty) {
        rm $old
    } else {
        log-warn $"($old) is no longer read: dot set ($differing | str join ', ') into ($options_file), then remove it"
    }
}
