use std/assert
use module.nu *
use ../../core/wallust/scripts/font.nu [font-load]

export const meta = {packages: {pacman: [bruno-bin bruno-cli]}}

def preferences []: nothing -> record {
    let file = xdg config bruno preferences.json
    let current = open-or-empty $file
    # declared every run: a key declared only while missing is dropped, and so deleted, by the next run
    let seen = $current.preferences?.onboarding?.lastSeenVersion? | default (package-version bruno-bin)
    let seen = if $seen == null { [] } else { [(json-set [preferences onboarding lastSeenVersion] $seen)] }
    let font = (font-load).mono
    assert ($font | is-not-empty) "bruno: the code font is empty"
    assert ("bruno-bin" in $meta.packages.pacman) "bruno: the version seen is asked of a package this module does not install"

    let edits = [
        (json-set [preferences font codeFont] $font)
        # bruno validates telemetry as an object; a bare boolean fails every save
        (json-set [preferences telemetry] {enabled: false})
        (json-set [preferences onboarding hasLaunchedBefore] true)
        (json-set [preferences onboarding hasSeenWelcomeModal] true)
    ] ++ $seen ++ [(json-set [version] ($current.version? | default "1"))]
    let paths = $edits | get path
    assert equal ($paths | uniq) $paths "bruno: a preference is set twice, the last one wins"
    let groups = $paths | each {|path| $path | drop } | where { is-not-empty }
    assert ($groups | all {|group| $group not-in $paths }) $"bruno: an edit replaces the group another one sets a key in: ($paths | to nuon)"
    assert ($paths | all {|path| $path.0 in [preferences version] }) $"bruno: an edit outside bruno's keys: ($paths | to nuon)"

    json-merge $file $edits
}

export def link [cfg: record] {
    [
        (preferences)
        # its bundled electron predates 38 and would run on scaled xwayland, unlike every other electron app here
        (desktop-exec bruno.desktop /opt/Bruno/bruno --args [--ozone-platform-hint=auto])
    ]
}

export def theme [cfg: record, wallpaper: string] {
    let written = preferences
    # link declares the same file: another kind here and each verb would take the other's keys for its own
    assert equal $written.kind json "bruno: the theme verb replaces preferences.json instead of merging"
    $written
}
