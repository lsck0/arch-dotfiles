use module.nu *
use ../../base/xdg/mod.nu [search-engine]
use ../firefox/mod.nu [SEARCH_TERMS]

# base/xdg: its search_url is the policy's default engine
export const meta = {reads: [base/xdg], packages: {pacman: [chromium browserpass browserpass-chromium]}}

const POLICY = "/etc/chromium/policies/managed/policy.json"
# Streaming keeps stream logins and history off Private; the owner's work profile has a data dir of its own
const PROFILES = {Default: Private, Streaming: Streaming}

# Forces system_theme and the profile's name, a missing profile's Preferences too: chromium keeps a seeded one on its
# first start. Declared even while it runs: one that rewrites Preferences on exit gets them again at the next apply.
def profile-style [dir: path]: nothing -> list<any> {
    $PROFILES | items {|profile, name|
        json-merge ($dir | path join $profile Preferences) [(json-set [extensions theme system_theme] 1) (json-set [profile name] $name)]
    }
}

export def link [cfg: record] {
    [
        (profile-style (xdg config chromium))
        # chromium 158 reads none of the distribution keys that would skip the first-run ui
        (file-text (xdg config chromium-flags.conf) "--no-first-run\n--ozone-platform-hint=auto\n")
        (files-into (xdg data applications) config/chromium-streaming.desktop)
        (desktop-override chromium.desktop { desktop-set {Name: "Chromium Private"} })
    ]
}

export def system [cfg: record] {
    let search = search-engine $cfg.deps."base/xdg".search_url $SEARCH_TERMS

    let text = open config/policy.json
        | upsert DefaultSearchProviderName $search.name | upsert DefaultSearchProviderSearchURL $search.url
        | to json --indent 2

    [(file-text $POLICY $"($text)\n")]
}
