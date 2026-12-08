use module.nu *
use ../firefox/mod.nu [SEARCH_ENGINE_HOMELAB SEARCH_ENGINE_OFF_HOMELAB SEARCH_URL_PATTERN search-name]

export const meta = {packages: {pacman: [chromium browserpass browserpass-chromium]}}

export const options = {
    # machine: the policy is /etc's, one for every login
    search_url: {
        type: string?
        default: null
        doc: "Default search engine, {searchTerms} is the query; unset, the homelab's searxng on a homelab machine, else duckduckgo"
        label: "Search engine URL"
        pattern: $SEARCH_URL_PATTERN
    }
}

const POLICY = "/etc/chromium/policies/managed/policy.json"
# Streaming keeps stream logins and history off Private; the owner's work profile has a data dir of its own
const PROFILES = {Default: Private, Streaming: Streaming}

# Forces system_theme and the profile's name, a missing profile's Preferences too: chromium keeps a seeded one on its
# first start. Chromium rewrites Preferences on exit, so the edits wait until it is closed and the next apply.
def profile-style [dir: path]: nothing -> list<any> {
    # pgrep over chromium alone: nu's ps --long walks every process, about 200 ms a link
    let running = ^pgrep -a -x chromium | complete | get stdout | lines | any { $in !~ '--user-data-dir=' }
    if $running { return [] }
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
    let search = if $cfg.search_url != null {
        {name: (search-name $cfg.search_url), url: $cfg.search_url}
    } else if (platform-has homelab) { $SEARCH_ENGINE_HOMELAB } else { $SEARCH_ENGINE_OFF_HOMELAB }
    let text = open config/policy.json
        | upsert DefaultSearchProviderName $search.name | upsert DefaultSearchProviderSearchURL $search.url
        | to json --indent 2
    [(file-text $POLICY $"($text)\n")]
}
