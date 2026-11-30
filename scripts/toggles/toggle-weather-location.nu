#!/usr/bin/env -S nu --no-config-file
# The one location every weather script shares: a manual pin, else geoclue, the timezone's coordinate, then ip geo.
# An owner's pin is configs/secrets/keys/weather-location.coords (the repo is public, the pin is where Luca lives), so
# it comes back on every machine; a login without unlocked secrets keeps its pin in the toggle's state file.

use lib.nu [switch-run state-file notify]
use ../lib/secrets.nu [secret-is-plaintext OWNER_WITNESS]
use ../lib/profile.nu [profile-has]
use ../../configs/desktop/quickshell/config/scripts/lib/shell.nu [prefs-load]

const AUTO_CACHE_MAX_AGE = 30min
const GEOCLUE_DEMO = "/usr/lib/geoclue-2.0/demos/where-am-i"
const GEOCLUE_AGENT = "/usr/lib/geoclue-2.0/demos/agent"
const GEOCLUE_TIMEOUT_S = 8
const GEOCLUE_ACCURACY_CITY = 4
const GEOCLUE_FIX_TIMEOUT_S = 6
const ZONE_TABS = ["/usr/share/zoneinfo/zone1970.tab" "/usr/share/zoneinfo/zone.tab"]
const IPGEO_URL = "https://ipapi.co/json/"
const IPGEO_TIMEOUT = 6sec
const COORD_DECIMALS = 2
# desktop/quickshell's weather_location_sources, through the shell's prefs.json; [] leaves only the manual pin
const SOURCES_DEFAULT = [geoclue timezone ipgeo]

const SECRET = path self ../../configs/secrets/keys/weather-location.coords
const WITNESS = path self ../.. | path join $OWNER_WITNESS

def owner-unlocked []: nothing -> bool { secret-is-plaintext $WITNESS }

# Unlocked, the pin is the secret; locked, git-crypt's blob is no pin, and an owner's locked secrets refuse a new one
# rather than leave it in plain state.
def manual-file []: nothing -> path {
    if (owner-unlocked) { return $SECRET }
    if (profile-has secrets) { error make {msg: "configs/secrets is locked: unlock it to pin the weather location"} }
    state-file weather-location.coords
}

def file-coords [file: path]: nothing -> any {
    if not ($file | path exists) or not (secret-is-plaintext $file) { return null }
    open --raw $file | str trim | if ($in | is-empty) { null } else { $in }
}

# The state file first: an owner never writes it (manual-file), so it holds only a login's own pin, or a test's.
def manual-coords []: nothing -> any {
    file-coords (state-file weather-location.coords) | default (if (owner-unlocked) { file-coords $SECRET })
}

# Both homes go: a pin left in the state file would come back once the secret is gone.
def manual-remove []: nothing -> nothing {
    if (owner-unlocked) { rm --force $SECRET }
    rm --force (state-file weather-location.coords)
}

def coords-format [lat: float, lon: float]: nothing -> string {
    $"($lat | into string --decimals $COORD_DECIMALS),($lon | into string --decimals $COORD_DECIMALS)"
}

def geoclue-coords []: nothing -> any {
    if not ($GEOCLUE_DEMO | path exists) or not ($GEOCLUE_AGENT | path exists) { return null }
    let agent = job spawn { ^$GEOCLUE_AGENT o+e> /dev/null }
    let output = ^timeout $GEOCLUE_TIMEOUT_S $GEOCLUE_DEMO -a $GEOCLUE_ACCURACY_CITY -t $GEOCLUE_FIX_TIMEOUT_S | complete | get stdout
    job kill $agent
    let found = $output | parse --regex 'Latitude:\s*(?<lat>-?[0-9.]+)[\s\S]*?Longitude:\s*(?<lon>-?[0-9.]+)' | get 0?
    if $found != null { coords-format ($found.lat | into float) ($found.lon | into float) }
}

def timezone-coords []: nothing -> any {
    let zone = ^timedatectl show -p Timezone --value | complete | get stdout | str trim
    let coord = $ZONE_TABS | where ($it | path exists) | each {|tab|
        open --raw $tab | lines | where not ($it starts-with "#") | split column "\t" code coord zones
            | where ($it.zones | split row "," | any { $in == $zone }) | get coord.0?
    } | compact | get 0?
    let parts = $coord | default "" | parse --regex '^(?<lat>[+-]\d{2})(?<lat_min>\d{2})(?<lat_sec>\d{2})?(?<lon>[+-]\d{3})(?<lon_min>\d{2})(?<lon_sec>\d{2})?$' | get 0?
    if $parts == null { return null }
    let degrees = {|deg, min, sec|
        let magnitude = ($deg | into int | math abs) + ($min | into int) / 60 + ($sec | default "0" | into int) / 3600
        if ($deg starts-with "-") { 0 - $magnitude } else { $magnitude }
    }
    coords-format (do $degrees $parts.lat $parts.lat_min $parts.lat_sec) (do $degrees $parts.lon $parts.lon_min $parts.lon_sec)
}

def ipgeo-coords []: nothing -> any {
    let reply = try { http get --max-time $IPGEO_TIMEOUT $IPGEO_URL } catch { {} }
    if $reply.latitude? == null or $reply.longitude? == null { return null }
    # a whole-number coordinate parses as an int, which a float parameter refuses
    try { coords-format ($reply.latitude | into float) ($reply.longitude | into float) } catch { null }
}

def sources []: nothing -> list<string> {
    let listed = prefs-load | get --optional weatherSources
    if ($listed | describe) =~ '^list' { $listed | where $it in $SOURCES_DEFAULT } else { $SOURCES_DEFAULT }
}

def resolve []: nothing -> string {
    let manual = manual-coords
    if $manual != null { return $"manual ($manual)" }
    let sources = sources
    let cache = state-file weather-location.auto --volatile
    # a cached fix from a source since taken off the list is a miss
    if ($cache | path exists) and ((date now) - (ls $cache | get 0.modified)) < $AUTO_CACHE_MAX_AGE {
        let cached = open --raw $cache | str trim
        if ($cached | split row " " | first) in $sources { return $cached }
    }
    for source in $sources {
        let coords = match $source { geoclue => (geoclue-coords), timezone => (timezone-coords), ipgeo => (ipgeo-coords) }
        if $coords != null {
            $"($source) ($coords)" | save --force $cache
            return $"($source) ($coords)"
        }
    }
    "none"
}

def --wrapped "main set" [...coords: string] {
    let parts = if ($coords | length) == 1 { $coords.0 | split row "," } else { $coords | first 2 }
    if ($parts | length) != 2 or ($parts | any { $in !~ '^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)$' }) {
        error make {msg: "usage: toggle-weather-location.nu set <lat> <lon> (decimal degrees)"}
    }
    let lat = $parts.0 | into float
    let lon = $parts.1 | into float
    if ($lat | math abs) > 90 or ($lon | math abs) > 180 {
        error make {msg: "lat must be in [-90, 90], lon in [-180, 180]"}
    }
    let coords = coords-format $lat $lon
    $coords | save --force (manual-file)
    notify "Weather location" "Set manually"
    $coords
}

def "main clear" [] {
    manual-remove
    notify "Weather location" "Back to automatic"
}

def "main resolve" [] { resolve }
def "main coords" [] { resolve | split row " " | get 1? | default "" }
def "main source" [] { resolve | split row " " | get 0 }

# Weather location (manual): get [--json] prints the state, on, off or toggle switches it, a bare call toggles;
# set <lat> <lon> pins a place, clear unpins, resolve, coords and source report it.
def main [action: string = "toggle", --json] {
    switch-run {
        label: "Weather location (manual)"
        is-on: {|| manual-coords | is-not-empty }
        on: {||
            let coords = resolve | split row " " | get 1?
            if $coords == null {
                error make {msg: "no location could be resolved to pin; use: toggle-weather-location.nu set <lat> <lon>"}
            }
            $coords | save --force (manual-file)
        }
        off: {|| manual-remove }
    } $action --json=$json
}
