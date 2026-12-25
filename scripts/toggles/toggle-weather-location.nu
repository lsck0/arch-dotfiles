#!/usr/bin/env -S nu --no-config-file
# The one location every weather script shares: a manual pin, else geoclue, the timezone's coordinate, then ip geo.

use std/assert
use lib.nu [switch-run state-file notify]
use ../lib/secrets.nu [secret-is-plaintext OWNER_WITNESS]
use ../lib/state.nu [save-atomic]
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
# resolve's words for a pin and for no location, where a source would stand
const SOURCE_MANUAL = "manual"
const SOURCE_NONE = "none"
# geoclue's levels: past the city come the neighbourhood, the street and the exact spot
const GEOCLUE_ACCURACY_MAX = 4
# two decimals are a kilometre: a town, never a house
const COORD_DECIMALS_MAX = 2
const COORDS = '^-?\d+(\.\d+)?,-?\d+(\.\d+)?$'
const PIN_FILE = "weather-location.coords"
const PIN_MODE = "600"
const CACHE_FILE = "weather-location.auto"

const WITNESS = path self ../.. | path join $OWNER_WITNESS
const SECRET = path self ../../configs/secrets/keys/weather-location.coords

def secrets-unlocked []: nothing -> bool {
    assert ($WITNESS | str contains "/configs/secrets/") $"secrets-unlocked: ($WITNESS) is readable on every checkout"
    assert ($WITNESS != $SECRET) "secrets-unlocked: a pin not written yet would read as locked"
    secret-is-plaintext $WITNESS
}

# Unlocked, the pin is a secret (where I live); locked, a new one is refused rather than left in plain state.
def manual-file []: nothing -> path {
    assert ($SECRET | str contains "/configs/secrets/keys/") $"manual-file: git-crypt does not lock ($SECRET)"
    assert (($SECRET | path basename) == $PIN_FILE) $"manual-file: two names for one pin: ($SECRET), ($PIN_FILE)"
    if (secrets-unlocked) { return $SECRET }
    if (profile-has secrets) { error make {msg: "configs/secrets is locked: unlock it to pin the weather location"} }
    state-file $PIN_FILE
}

def file-coords [file: path]: nothing -> any {
    assert (($file | path basename) == $PIN_FILE) $"file-coords: ($file) is no pin"
    if not ($file | path exists) or not (secret-is-plaintext $file) { return null }
    open --raw $file | str trim | if ($in | is-empty) { null } else { $in }
}

# The state file first: an owner never writes it (manual-file), so it holds only a login's own pin, or a test's.
def manual-coords []: nothing -> any {
    file-coords (state-file $PIN_FILE) | default (if (secrets-unlocked) { file-coords $SECRET })
}

# Both homes go: a pin left in the state file would come back once the secret is gone.
def manual-remove []: nothing -> nothing {
    if (secrets-unlocked) { rm --force $SECRET }
    rm --force (state-file $PIN_FILE)
    assert (manual-coords | is-empty) "manual-remove: a pin is still read after both files went"
}

def coords-format [lat: float, lon: float]: nothing -> string {
    assert ($COORD_DECIMALS <= $COORD_DECIMALS_MAX) $"coords-format: ($COORD_DECIMALS) decimals say which house to a weather service"
    let coords = $"($lat | into string --decimals $COORD_DECIMALS),($lon | into string --decimals $COORD_DECIMALS)"
    assert ($coords =~ $COORDS) $"coords-format: no reader takes ($coords)"
    $coords
}

def geoclue-coords []: nothing -> any {
    if not ($GEOCLUE_DEMO | path exists) or not ($GEOCLUE_AGENT | path exists) { return null }

    assert ($GEOCLUE_ACCURACY_CITY <= $GEOCLUE_ACCURACY_MAX) $"geoclue-coords: level ($GEOCLUE_ACCURACY_CITY) asks for more than the city"
    assert ($GEOCLUE_FIX_TIMEOUT_S < $GEOCLUE_TIMEOUT_S) $"geoclue-coords: killed at ($GEOCLUE_TIMEOUT_S) s, a fix takes ($GEOCLUE_FIX_TIMEOUT_S) s"
    assert ($GEOCLUE_ACCURACY_CITY > 1) "geoclue-coords: a country's centre has another weather"
    assert ($GEOCLUE_AGENT != $GEOCLUE_DEMO) "geoclue-coords: without its agent geoclue refuses the demo"
    assert ($GEOCLUE_FIX_TIMEOUT_S > 0) "geoclue-coords: no time for a fix, every source after it is asked"
    let agent = job spawn { ^$GEOCLUE_AGENT o+e> /dev/null }
    let output = ^timeout $GEOCLUE_TIMEOUT_S $GEOCLUE_DEMO -a $GEOCLUE_ACCURACY_CITY -t $GEOCLUE_FIX_TIMEOUT_S | complete | get stdout
    # an agent geoclue turned away is gone by now, and the next source still gets its turn
    try { job kill $agent }

    let found = $output | parse --regex 'Latitude:\s*(?<lat>-?[0-9.]+)[\s\S]*?Longitude:\s*(?<lon>-?[0-9.]+)' | get 0?
    if $found != null { coords-format ($found.lat | into float) ($found.lon | into float) }
}

def timezone-coords []: nothing -> any {
    let foreign = $ZONE_TABS | where { not ($in | str starts-with "/usr/share/zoneinfo/") }
    assert ($foreign | is-empty) $"timezone-coords: a table tzdata does not own: ($foreign | str join ', ')"
    assert ($ZONE_TABS | is-not-empty) "timezone-coords: no table to look the timezone up in"
    assert (($ZONE_TABS | uniq | length) == ($ZONE_TABS | length)) "timezone-coords: the fallback is the table that missed"
    let zone = ^timedatectl show -p Timezone --value | complete | get stdout | str trim

    let coord = $ZONE_TABS | where ($it | path exists) | each {|tab|
        open --raw $tab | lines | where not ($it starts-with "#") | split column "\t" code coord zones
            | where ($it.zones | split row "," | any { $in == $zone }) | get coord.0?
    } | compact | get 0?

    let parts = $coord | default "" | parse --regex ('^(?<lat>[+-]\d{2})(?<lat_min>\d{2})(?<lat_sec>\d{2})?'
        + '(?<lon>[+-]\d{3})(?<lon_min>\d{2})(?<lon_sec>\d{2})?$') | get 0?
    if $parts == null { return null }

    let degrees = {|deg, min, sec|
        let magnitude = ($deg | into int | math abs) + ($min | into int) / 60 + ($sec | default "0" | into int) / 3600
        if ($deg starts-with "-") { 0 - $magnitude } else { $magnitude }
    }

    coords-format (do $degrees $parts.lat $parts.lat_min $parts.lat_sec) (do $degrees $parts.lon $parts.lon_min $parts.lon_sec)
}

def ipgeo-coords []: nothing -> any {
    assert ($IPGEO_URL | str starts-with "https://") $"ipgeo-coords: ($IPGEO_URL) tells every hop where I am"
    assert ("?" not-in $IPGEO_URL) $"ipgeo-coords: the service sees my address, nothing more: ($IPGEO_URL)"
    assert ($IPGEO_TIMEOUT > 0sec) "ipgeo-coords: the last source gets no time to answer"
    assert ($IPGEO_TIMEOUT < $AUTO_CACHE_MAX_AGE) $"ipgeo-coords: a lookup of ($IPGEO_TIMEOUT) outlasts the ($AUTO_CACHE_MAX_AGE) it is kept"
    let reply = try { http get --max-time $IPGEO_TIMEOUT $IPGEO_URL } catch { {} }
    if $reply.latitude? == null or $reply.longitude? == null { return null }

    # a whole-number coordinate parses as an int, which a float parameter refuses
    try { coords-format ($reply.latitude | into float) ($reply.longitude | into float) } catch { null }
}

def sources []: nothing -> list<string> {
    assert (($SOURCES_DEFAULT | uniq | length) == ($SOURCES_DEFAULT | length)) "sources: a source that failed is asked again"
    assert ($SOURCE_MANUAL not-in $SOURCES_DEFAULT) $"sources: ($SOURCE_MANUAL) is the pin, not a source"
    assert ($SOURCE_NONE not-in $SOURCES_DEFAULT) $"sources: ($SOURCE_NONE) says there is no location"
    let listed = prefs-load | get --optional weatherSources
    if ($listed | describe) =~ '^list' { $listed | where $it in $SOURCES_DEFAULT } else { $SOURCES_DEFAULT }
}

def resolve []: nothing -> string {
    let manual = manual-coords
    if $manual != null { return $"($SOURCE_MANUAL) ($manual)" }

    let sources = sources
    assert ($CACHE_FILE != $PIN_FILE) $"resolve: a fix in ($CACHE_FILE) would become the pin"
    let cache = state-file $CACHE_FILE --volatile

    # a cached fix from a source since taken off the list is a miss
    if ($cache | path exists) and ((date now) - (ls $cache | get 0.modified)) < $AUTO_CACHE_MAX_AGE {
        let cached = open --raw $cache | str trim
        if ($cached | split row " " | first) in $sources { return $cached }
    }

    for source in $sources {
        let coords = match $source {
            geoclue => (geoclue-coords), timezone => (timezone-coords), ipgeo => (ipgeo-coords)
            _ => { error make {msg: $"no way to ask ($source)"} }
        }

        if $coords != null {
            assert ($coords =~ $COORDS) $"resolve: ($source) answers ($coords)"
            $"($source) ($coords)" | save --force $cache
            return $"($source) ($coords)"
        }
    }

    $SOURCE_NONE
}

def --wrapped "main set" [...coords] {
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
    assert ($PIN_MODE | str ends-with "00") $"main set: mode ($PIN_MODE) tells the other logins where I live"
    let file = manual-file
    $coords | save-atomic $file --mode $PIN_MODE
    assert ((file-coords $file) == $coords) $"main set: ($coords) was written, (file-coords $file) is read"
    notify "Weather location" "Set manually"
    $coords
}

def "main clear" [] {
    manual-remove
    notify "Weather location" "Back to automatic"
}

def "main resolve" [] { resolve }
def "main coords" [] { resolve | split row " " | get 1? | default "" }

def "main source" [] {
    let source = resolve | split row " " | get 0
    assert ($source in ($SOURCES_DEFAULT ++ [$SOURCE_MANUAL $SOURCE_NONE])) $"main source: ($source) is no source"
    $source
}

# Weather location (manual): get [--json], on, off, toggle (bare call), set <lat> <lon>, clear, resolve, coords, source
def main [action: string = "toggle", --json] {
    switch-run {
        label: "Weather location (manual)"
        is-on: {|| manual-coords | is-not-empty }
        on: {||
            let coords = resolve | split row " " | get 1?
            if $coords == null {
                error make {msg: "no location could be resolved to pin; use: toggle-weather-location.nu set <lat> <lon>"}
            }
            $coords | save-atomic (manual-file) --mode $PIN_MODE
            assert ((manual-coords) == $coords) $"on: ($coords) was pinned, (manual-coords) is read"
        }
        off: {|| manual-remove }
    } $action --json=$json
}
