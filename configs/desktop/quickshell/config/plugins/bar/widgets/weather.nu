#!/usr/bin/env -S nu --no-config-file
# location privacy: replies pass LEAK_KEYS before caching; a geocode keeps only country_code and ADDRESS_KEYS

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join ../../../scripts/lib/shell.nu) [
    EPOCH_S_MAX dir-create dotfiles-repo epoch-now file-save-atomic prefs-load xdg-path
]

const LOCATION_TOGGLE = "scripts/toggles/toggle-weather-location.nu"
const LEAK_KEYS = [
    latitude longitude lat lon coords elevation timezone timezone_abbreviation sunrise sunset daylight_duration
    nearest_area location place area areadesc geocode polygon sendername sender web contact country county state city
    headline description instruction
]

const FORECAST_TIMEOUT = 12sec
const FORECAST_URL = (
    "https://api.open-meteo.com/v1/forecast?latitude={lat}&longitude={lon}"
    + "&current=temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,is_day,precipitation,cloud_cover,"
    + "wind_speed_10m,wind_direction_10m,wind_gusts_10m,uv_index,pressure_msl"
    + "&hourly=temperature_2m,relative_humidity_2m,precipitation,precipitation_probability,weather_code,is_day"
    + "&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_sum,precipitation_probability_max,"
    + "wind_speed_10m_max,uv_index_max"
    + "&timezone=auto&forecast_days=4&forecast_hours=24"
)
const FORECAST_CURRENT = {
    temp: temperature_2m feelsLike: apparent_temperature humidity: relative_humidity_2m code: weather_code isDay: is_day
    precip: precipitation cloud: cloud_cover wind: wind_speed_10m windDir: wind_direction_10m gust: wind_gusts_10m
    uv: uv_index pressure: pressure_msl
}
const FORECAST_HOURLY = {
    temp: temperature_2m humidity: relative_humidity_2m precip: precipitation pop: precipitation_probability
    code: weather_code isDay: is_day
}
const FORECAST_DAILY = {
    code: weather_code hi: temperature_2m_max lo: temperature_2m_min precip: precipitation_sum
    pop: precipitation_probability_max windMax: wind_speed_10m_max uvMax: uv_index_max
}
# Beaufort 6, a strong breeze, in each wind unit the reply can carry (open-meteo writes mph as "mp/h")
const WINDY = {"km/h": 39.0, "mp/h": 24.2}
const MILES_PER_KM = 0.621371
const IMPERIAL_QUERY = "&temperature_unit=fahrenheit&wind_speed_unit=mph&precipitation_unit=inch"

const RADAR_ZOOM = 7
const RADAR_SIZE_PX = 512
const RADAR_COLOUR = "4"
const RADAR_OPTIONS = "1_1"
const RADAR_HISTORY_MIN = 240
const RADAR_STEP_MIN = 10
const RADAR_MAX_AGE = 540sec
const RADAR_DOWNLOADS_PARALLEL = 10
const RADAR_INDEX_TIMEOUT = 12sec
const RADAR_FRAME_TIMEOUT = 15sec
const PNG_MAGIC = 0x[504E47]
const DWD_LATENCY_S = 300
const DWD_LAT_RANGE = [47.0 55.1]
const DWD_LON_RANGE = [5.8 15.1]
const DWD_URL = "https://maps.dwd.de/geoserver/dwd/wms?"
const DWD_LAYER = "dwd:Radar_rv_product_1x1km_ger"
const RAINVIEWER_INDEX_URL = "https://api.rainviewer.com/public/weather-maps.json"
const RAINVIEWER_HOST = "https://tilecache.rainviewer.com"
# provider scales folded into one theme-free white mask, opacity stepping with rate; no data and range edge stay clear
const RADAR_SCALES = {
    dwd: {
        shade: ["#7D7D7D" "#FB00FF"]
        levels: [
            [level colours];
            ["40%" ["#33FFFF" "#1ACC9A"]]
            ["55%" ["#019934" "#4DB31B"]]
            ["70%" ["#99CC01" "#CCE601"]]
            ["85%" ["#FFFF01" "#FFC401" "#FF8901"]]
            ["100%" ["#FF4501" "#FE0000" "#E5004C" "#CC0098" "#6600CB" "#0000FE"]]
        ]
    }
    rainviewer: {
        shade: []
        levels: [
            [level colours];
            # drizzle, already fading by its own alpha
            ["45%" ["#636159" "#726E61" "#827B69" "#928871" "#CEC087"]]
            ["40%" ["#88DDEE"]]
            ["55%" ["#00A3E0" "#0077AA"]]
            ["70%" ["#005588"]]
            ["85%" ["#FFEE00" "#FFAA00"]]
            ["100%" ["#FF4400" "#C10000" "#FFAAFF" "#FF77FF" "#FFFFFF"]]
        ]
    }
}
# topography from DWD's GeoServer at the radar's extent and pixel size; it never changes, so fetched once per extent
const BASE_TIMEOUT = 30sec
const BASE_RELIEF = [[layer style]; ["dwd:Natural_Earth_Map" ""]]
const BASE_LINES_DWD = [[layer style]; ["dwd:Warngebiete_Bundeslaender" "Warngebiete_Grenzen"] ["dwd:Laender" "Laender_schwarz"]]
const BASE_LINES_WORLD = [[layer style]; ["dwd:Laender" "Laender_schwarz"]]
# licence conditions: DWD's service and Bundeslaender under dl-de/by-2.0; Natural Earth and VMAP0 are public domain
const BASE_ATTRIBUTION_DWD = ["Deutscher Wetterdienst" "GeoBasis-DE / BKG"]
const BASE_ATTRIBUTION_WORLD = ["Deutscher Wetterdienst"]
# each mask part's ink, the panel tints it: shaded slopes darker than lowlands, water, then the border lines
const BASE_INK = {relief: 0.35, water: 0.3, lines: 0.7, relief_level: "18%,60%", water_blue_over_red: 0.12, water_blur: "0x0.7"}
const MERCATOR_Z0_M_PER_PX = 156543.03392
const EARTH_RADIUS_M = 6378137.0
const RADIANS_PER_DEGREE = 0.017453292519943295

const FIELD_GRID = 5
const FIELD_MAX_AGE = 540sec
const FIELD_TIMEOUT = 20sec
const FIELD_URL = "https://api.open-meteo.com/v1/forecast?"
const METRES_PER_DEGREE_LAT = 111320.0
const FIELD_COS_MIN = 0.15

const PLACE_MAX_AGE = 30day
const FEED_MAX_AGE = 600sec
const PLACE_TIMEOUT = 15sec
const FEED_TIMEOUT = 20sec
# zoom=8 is county level, never street level
const NOMINATIM_URL = (
    "https://nominatim.openstreetmap.org/reverse?format=jsonv2&addressdetails=1&zoom=8&accept-language=en"
    + "&lat={lat}&lon={lon}"
)
# nominatim refuses requests without a user agent
const NOMINATIM_USER_AGENT = "arch-dotfiles-quickshell/1.0 (personal desktop shell)"
const FEED_URL = "https://feeds.meteoalarm.org/api/v1/warnings/feeds-{slug}"
const FEED_SLUGS = {
    at: austria ba: bosnia-herzegovina be: belgium bg: bulgaria ch: switzerland cy: cyprus cz: czechia de: germany
    dk: denmark ee: estonia es: spain fi: finland fr: france gb: united-kingdom gr: greece hr: croatia hu: hungary
    ie: ireland il: israel is: iceland it: italy lt: lithuania lu: luxembourg lv: latvia md: moldova me: montenegro
    mk: north-macedonia mt: malta nl: netherlands no: norway pl: poland pt: portugal ro: romania rs: serbia se: sweden
    si: slovenia sk: slovakia ua: ukraine
}
const AREA_WORDS_GENERIC = [
    kreis landkreis stadt stadtkreis county city region province provincia departement district council borough
    comune gemeente kommune and of the und de la le les der die das en y
]
const AREA_TOKEN_LENGTH_MIN = 4
const AREA_FOLD_RULES = "::NFKD; ::[:Nonspacing Mark:] Remove;"
const ADDRESS_KEYS = [county state state_district region city municipality town province]
const ALERT_LEVEL_MIN = 2
const ALERTS_COUNT_MAX = 6
const ALERT_EVENT_LENGTH_MAX = 80
const REASON_LENGTH_MAX = 120
const PLACE_KEY = '^[0-9a-f]{64}$'
const COORDS_BBOX = '^-?[0-9.]+(,-?[0-9.]+){3}$'
# the generations radar-get and base-for prune, everything else in the radar dir stays
const RADAR_STAGE = '/f-\d+$'
const BASE_FILE = '/base-[0-9a-f]+-[0-9a-f]+\.png$'

def failure [error: string]: nothing -> record { {ok: false, error: $error} }

def cache-path [name: string]: nothing -> path {
    assert ($name =~ '^[a-z0-9/.-]+$') $"cache-path: ($name) carries more than a fixed name"
    xdg-path cache quickshell $name
}

def http-fetch [url: string, timeout: duration, headers: list = []]: nothing -> any {
    assert ($timeout > 0sec) $"http-fetch: no time to answer: ($timeout)"
    assert (($headers | length) mod 2 == 0) $"http-fetch: a header without its value, ($headers | length) words"
    try { http get --raw --allow-errors --max-time $timeout --headers $headers $url } catch { null }
}

def cache-load [path: path, max_age: duration]: nothing -> any {
    assert ($path | str starts-with "/") $"cache-load: ($path) is not absolute"
    assert ($max_age > 0sec) $"cache-load: nothing is ever fresh within ($max_age)"
    if not ($path | path exists) { return null }
    let entry = ls -l $path | first
    if $entry.size > 0b and (date now) - $entry.modified < $max_age {
        try { open --raw $path | from json } catch { null }
    }
}

def location-resolve []: nothing -> any {
    let words = try {
        ^(dotfiles-repo | path join $LOCATION_TOGGLE) resolve | complete | get stdout | str trim | split row -r '\s+'
    } catch { return null }
    if ($words | length) < 2 or $words.0 == "none" { return null }
    assert ($words.0 =~ '^[a-z]+$') "location-resolve: the source is published, it may only name where the place came from"
    let coords = $words.1 | split row ","
    if ([$coords.0 ($coords | last)] | any {|c| try { $c | into float; false } catch { true } }) { return null }

    {source: $words.0, lat: $coords.0, lon: ($coords | last)}
}

def location-leak-find [node: any, path: string = ""]: nothing -> any {
    match ($node | describe -d | get type) {
        record => {
            $node | transpose key value | each {|kv|
                if ($kv.key | str lowercase) in $LEAK_KEYS { $"($path).($kv.key)" } else {
                    location-leak-find $kv.value $"($path).($kv.key)"
                }
            } | compact | get 0?
        }
        list => {
            $node | enumerate | each {|it| location-leak-find $it.item $"($path)[($it.index)]" } | compact | get 0?
        }
        _ => null
    }
}

def reply-publish [reply: record, cache: path]: nothing -> record {
    assert ($reply.ok? == true) $"reply-publish: a failure would replace the cached reply: ($reply | to nuon)"
    assert ($LEAK_KEYS == ($LEAK_KEYS | str lowercase)) "reply-publish: LEAK_KEYS is compared in lower case"
    let leak = location-leak-find $reply
    if $leak != null { return (failure $"location field leaked: ($leak)") }
    $reply | to json -r | file-save-atomic $cache
    assert (($cache | path type) == file) $"reply-publish: ($cache) was not written"
    $reply
}

def series-pick [source: record, variables: record, index: int]: nothing -> record {
    assert ($index >= 0) $"series-pick: hour or day ($index)"
    let read = $variables | values
    assert (($read | uniq) == $read) $"series-pick: two fields of one variable: ($variables | to nuon)"
    $variables | items {|key, variable| {$key: ($source | get -o $variable | get -o $index | default 0)} } | into record
}

# Unix seconds: absolute, so a cached reply stays right, and zoneless, so it cannot hint the timezone.
def iso-to-epoch [value: any]: nothing -> any {
    try { $value | into datetime | into int | $in // 1_000_000_000 } catch { null }
}

def png-fetch [url: string, file: path, timeout: duration]: nothing -> bool {
    assert ($file | str ends-with .png) $"png-fetch: magick reads the format off the name of ($file)"
    assert (($PNG_MAGIC | bytes length) < 8) "png-fetch: PNG_MAGIC does not fit the signature it is searched in"
    let body = http-fetch $url $timeout
    if ($body | describe) != binary or ($body | bytes at 0..7 | bytes index-of $PNG_MAGIC) < 0 { return false }
    $body | file-save-atomic $file
    true
}

def radar-span-km [lat: float]: nothing -> int {
    assert ($RADAR_ZOOM in 0..7) $"radar-span-km: rainviewer has no zoom ($RADAR_ZOOM)"
    $RADAR_SIZE_PX * $MERCATOR_Z0_M_PER_PX * ($lat | math cos -d) / (2 ** $RADAR_ZOOM) / 1000 | math round
}

def forecast-fallback [error: string]: nothing -> record {
    let cache = cache-path weather.json
    let stale = try { open --raw $cache | from json } catch { null }
    if $stale == null { return (failure $error) }
    assert ($stale.ok? == true) $"forecast-fallback: ($cache) holds a failure, reply-publish writes none"
    let age_min = (date now) - (ls -l $cache | first | get modified) | $in / 1min | math floor
    $stale | upsert stale true | upsert ageMin $age_min | upsert error $error
}

export def windy-threshold [unit?: string]: nothing -> float {
    assert ("km/h" in $WINDY) "windy-threshold: the fallback unit has no threshold"
    let ratio = ($WINDY | get "mp/h") / ($WINDY | get "km/h")
    assert (($ratio - $MILES_PER_KM | math abs) < 0.001) $"windy-threshold: two strengths of wind, ($WINDY | to nuon)"
    let threshold = $WINDY | get --optional ($unit | default "km/h") | default ($WINDY | get "km/h")
    assert ($threshold > 0) $"windy-threshold: every day is windy from ($threshold)"
    $threshold
}

def forecast-get []: nothing -> record {
    let unasked = [$FORECAST_CURRENT $FORECAST_HOURLY $FORECAST_DAILY] | each { values } | flatten
        | where not ($FORECAST_URL | str contains $it)
    assert ($unasked | is-empty) $"forecast-get: read as 0 forever, never asked for: ($unasked | to nuon)"
    assert ($FORECAST_URL starts-with "https://") "forecast-get: the coordinates would travel in the clear"
    assert ($IMPERIAL_QUERY starts-with "&") "forecast-get: IMPERIAL_QUERY would run into the last parameter"
    let location = location-resolve
    if $location == null { return (forecast-fallback "no location") }
    # weather_units in mod.nu, through prefs.json; metric is open-meteo's default and adds nothing
    let imperial = (prefs-load | get --optional weatherUnits) == "imperial"
    let url = ({lat: $location.lat, lon: $location.lon} | format pattern $FORECAST_URL) + (if $imperial { $IMPERIAL_QUERY } else { "" })
    assert ($url !~ '[{}]') "forecast-get: a field of FORECAST_URL left unfilled"
    let raw = http-fetch $url $FORECAST_TIMEOUT
    if ($raw | is-empty) { return (forecast-fallback "offline") }
    let d = try { $raw | from json } catch { return (forecast-fallback "bad response") }

    if ($d | describe -d | get type) != record or "current" not-in $d or "daily" not-in $d {
        let reason = try { $d.reason? | default "unexpected response" | into string } catch { "unexpected response" }
        return (forecast-fallback ($reason | str substring ..<$REASON_LENGTH_MAX))
    }

    let hourly = $d.hourly? | default {}
    let hours = $hourly.time? | default [] | enumerate | each {|it|
        {h: ($it.item | str substring 11..12)} | merge (series-pick $hourly $FORECAST_HOURLY $it.index)
    }
    let units = $d.current_units? | default {}
    let windy = windy-threshold $units.wind_speed_10m?
    let today = date now | format date "%F"
    let tomorrow = (date now) + 1day | format date "%F"
    let days = $d.daily.time? | default [] | enumerate | each {|it|
        let label = if $it.item == $today { "Today" } else if $it.item == $tomorrow { "Tomorrow" } else {
            with-env {LC_ALL: C} { $it.item | into datetime | format date "%a" }
        }
        let day = {label: $label} | merge (series-pick $d.daily $FORECAST_DAILY $it.index)
        $day | insert windy ($day.windMax >= $windy)
    }
    let current = $FORECAST_CURRENT | items {|key, variable| {$key: ($d.current | get -o $variable | default 0)} }
    | into record
    assert (($current | columns) == ($FORECAST_CURRENT | columns)) $"forecast-get: current holds ($current | columns | to nuon)"
    reply-publish {
        ok: true
        source: $location.source
        stale: false
        current: ($current | update isDay ($d.current.is_day? | default 1))
        units: {
            temp: ($units.temperature_2m? | default "\u{b0}C")
            wind: ($units.wind_speed_10m? | default "km/h")
            precip: ($units.precipitation? | default "mm")
            pressure: ($units.pressure_msl? | default "hPa")
        }
        hourly: $hours
        daily: $days
    } (cache-path weather.json)
}

# The radar's EPSG:3857 extent around the place; every layer shares it so they align pixel for pixel.
export def radar-bbox [lat: float, lon: float]: nothing -> string {
    let world_m = 2 * 180 * $RADIANS_PER_DEGREE * $EARTH_RADIUS_M
    assert (($world_m - 256 * $MERCATOR_Z0_M_PER_PX | math abs) < 1) $"radar-bbox: the tile and the globe differ, ($world_m) m around"
    let x = $lon * $RADIANS_PER_DEGREE * $EARTH_RADIUS_M
    let y = ($lat / 2 + 45 | math tan -d | math ln) * $EARTH_RADIUS_M
    let half = $RADAR_SIZE_PX * $MERCATOR_Z0_M_PER_PX / (2 ** $RADAR_ZOOM) / 2
    assert ($half > 0) $"radar-bbox: an extent of ($half) m"
    [($x - $half) ($y - $half) ($x + $half) ($y + $half)] | each { into string --decimals 6 } | str join ","
}

# The extent hashed, so the radar and its topography can be matched on disk without coordinates.
export def radar-extent [lat: float, lon: float]: nothing -> string {
    let bbox = radar-bbox $lat $lon
    assert ($bbox =~ $COORDS_BBOX) "radar-extent: the bbox is not four numbers, every place would hash alike"
    $bbox | hash sha256
}

export def dwd-covers [lat: float, lon: float]: nothing -> bool {
    assert ($DWD_LAT_RANGE.0 < $DWD_LAT_RANGE.1) $"dwd-covers: no latitude is in ($DWD_LAT_RANGE | to nuon)"
    assert ($DWD_LON_RANGE.0 < $DWD_LON_RANGE.1) $"dwd-covers: no longitude is in ($DWD_LON_RANGE | to nuon)"
    ($lat >= $DWD_LAT_RANGE.0 and $lat <= $DWD_LAT_RANGE.1 and $lon >= $DWD_LON_RANGE.0 and $lon <= $DWD_LON_RANGE.1)
}

def wms-url [layers: table, bbox: string, transparent: bool, time?: string]: nothing -> string {
    assert ($layers | is-not-empty) "wms-url: a map without a layer"
    assert ($DWD_URL ends-with "?") $"wms-url: the query would run into the path of ($DWD_URL)"
    assert ($bbox =~ $COORDS_BBOX) $"wms-url: a bbox of ($bbox | split row ',' | length) parts"
    assert ($time == null or $time ends-with "Z") $"wms-url: ($time) is not utc"
    let query = {
        service: WMS version: "1.1.1" request: GetMap layers: ($layers.layer | str join ",")
        styles: ($layers.style | str join ",") srs: "EPSG:3857" bbox: $bbox width: $RADAR_SIZE_PX height: $RADAR_SIZE_PX
        format: "image/png" transparent: ($transparent | into string)
    }
    $DWD_URL + ($query | merge (if $time == null { {} } else { {time: $time} }) | url build-query)
}

export def radar-plan-dwd [lat: float, lon: float]: nothing -> table {
    let step_s = $RADAR_STEP_MIN * 60
    let latest = ((epoch-now) - $DWD_LATENCY_S) // $step_s * $step_s
    assert ($DWD_LATENCY_S < $step_s) $"radar-plan-dwd: ($DWD_LATENCY_S)s late, a whole step of ($step_s)s is given away"
    assert ($RADAR_HISTORY_MIN mod $RADAR_STEP_MIN == 0) $"radar-plan-dwd: ($RADAR_HISTORY_MIN) min end between two steps"
    let bbox = radar-bbox $lat $lon
    let plan = seq ($latest - $RADAR_HISTORY_MIN * 60) $step_s $latest | each {|unix_s|
        let time = $unix_s * 1_000_000_000 | into datetime | format date "%Y-%m-%dT%H:%M:00.000Z"
        let layers = [{layer: $DWD_LAYER, style: ""}]
        {unix_s: $unix_s, url: (wms-url $layers $bbox true $time), forecast: false}
    }
    let newest = $plan | last | get unix_s
    assert ($newest == $latest) $"radar-plan-dwd: the newest frame is ($latest - $newest)s behind"
    $plan
}

def radar-plan-rainviewer [lat: float, lon: float]: nothing -> any {
    assert ($RADAR_SIZE_PX in [256 512]) $"radar-plan-rainviewer: no tiles of ($RADAR_SIZE_PX) px"
    assert ($RAINVIEWER_HOST starts-with "https://") "radar-plan-rainviewer: the coordinates would travel in the clear"
    let body = http-fetch $RAINVIEWER_INDEX_URL $RADAR_INDEX_TIMEOUT
    if ($body | is-empty) { return "offline" }

    try {
        let index = $body | from json
        let radar = $index.radar? | default {}
        let host = $index.host? | default $RAINVIEWER_HOST
        let tile = $"/($RADAR_SIZE_PX)/($RADAR_ZOOM)/($lat)/($lon)/($RADAR_COLOUR)/($RADAR_OPTIONS).png"
        let frames = ($radar.past? | default [] | each { {frame: $in, forecast: false} }
            | append ($radar.nowcast? | default [] | each { {frame: $in, forecast: true} }))
        let plan = $frames | last ($RADAR_HISTORY_MIN // $RADAR_STEP_MIN + 1) | each {|f|
            let url = $"($host)($f.frame.path? | default '')($tile)"
            {unix_s: ($f.frame.time? | default 0 | into int), url: $url, forecast: $f.forecast}
        }
        if ($plan | is-empty) { "bad index" } else { $plan }
    } catch { "bad index" }
}

# Snaps pixels to the scale's nearest colour, writes white at level times source alpha; the panel tints it.
def radar-mask [file: path, scale: record]: nothing -> bool {
    assert ($file | path exists) $"radar-mask: no frame ($file)"
    let rain = $scale.levels | get colours | flatten
    assert (($rain | uniq) == $rain) "radar-mask: a colour under two levels, the later one wins"
    assert ($rain | all { $in not-in $scale.shade }) "radar-mask: a rain colour is cleared as shade"
    let opaque = {|colours| $colours | each {|c| [-opaque $c] } | flatten }
    let palette = $scale.shade ++ ($scale.levels | get colours | flatten) | each { $"xc:($in)" }
    let levels = $scale.levels | each {|row| [-fill $"gray\(($row.level)\)"] ++ (do $opaque $row.colours) } | flatten
    let args = [
        $file -write mpr:src +delete
        ...$palette +append -write mpr:palette +delete
        mpr:src -alpha extract -write mpr:alpha +delete
        mpr:src -alpha off +dither -remap mpr:palette -write mpr:snapped +delete
        "(" mpr:snapped -fill black ...(do $opaque $scale.shade) -fill white +opaque black ")"
        "(" mpr:snapped -fill black ...(do $opaque $scale.shade) ...$levels mpr:alpha -compose multiply -composite ")"
        -alpha off -compose copy-opacity -composite $file
    ]

    (^magick ...$args | complete).exit_code == 0
}

def radar-get [lat: float, lon: float]: nothing -> record {
    assert ($RADAR_MAX_AGE < $RADAR_STEP_MIN * 1min) $"radar-get: cached for ($RADAR_MAX_AGE), a new frame comes every ($RADAR_STEP_MIN) min"
    assert ($RADAR_FRAME_TIMEOUT < $RADAR_MAX_AGE) $"radar-get: a frame may take ($RADAR_FRAME_TIMEOUT), the reply holds ($RADAR_MAX_AGE)"
    let key = place-key $lat $lon
    let manifest = cache-path radar/frames.json
    let cached = cache-load $manifest $RADAR_MAX_AGE | reply-current $key
    if $cached != null { return $cached }

    let in_dwd = dwd-covers $lat $lon
    let plan = if $in_dwd { radar-plan-dwd $lat $lon } else { radar-plan-rainviewer $lat $lon }
    let scale = if $in_dwd { $RADAR_SCALES.dwd } else { $RADAR_SCALES.rainviewer }
    if ($plan | describe) == string { return (failure $plan) }

    let now_s = epoch-now
    let radar_dir = cache-path radar
    let stage = $radar_dir | path join $"f-($now_s)"
    assert ($stage =~ $RADAR_STAGE) $"radar-get: ($stage) is never pruned"
    rm -rf $stage
    try { dir-create $stage } catch { return (failure "cache unavailable") }
    let frames = $plan | enumerate | par-each --keep-order --threads $RADAR_DOWNLOADS_PARALLEL {|it|
        let file = $stage | path join $"frame-($it.index | fill -a r -c '0' -w 2).png"
        if (png-fetch $it.item.url $file $RADAR_FRAME_TIMEOUT) and (radar-mask $file $scale) {
            {file: $file, minutes: (($it.item.unix_s - $now_s) / 60 | math round), forecast: $it.item.forecast}
        }
    } | compact
    assert (($frames | length) <= ($plan | length)) $"radar-get: ($frames | length) frames of ($plan | length)"
    let reply = if ($frames | is-empty) { failure "no frames" } else {
        # licence condition, the attribution must be displayed
        let attribution = if $in_dwd { "Deutscher Wetterdienst" } else { "RainViewer" }
        reply-publish {
            ok: true, frames: $frames, spanKm: (radar-span-km $lat), attribution: $attribution, key: $key
            extent: (radar-extent $lat $lon)
        } $manifest
    }
    # prune only after publishing, a failed run keeps the live generation
    let doomed = if $reply.ok { ls $radar_dir | where name =~ $RADAR_STAGE and name != $stage | get name } else {
        [$stage]
    }
    assert ($doomed | all { $in starts-with $"($radar_dir)/" }) $"radar-get: would delete outside ($radar_dir): ($doomed | to nuon)"
    assert (not $reply.ok or $stage not-in $doomed) "radar-get: would delete the frames just published"
    $doomed | each { rm -rf $in }

    $reply
}

# The topography's WMS requests, attribution and the recipe a cached mask must match.
export def base-plan [lat: float, lon: float]: nothing -> record {
    let bbox = radar-bbox $lat $lon
    let in_dwd = dwd-covers $lat $lon
    let lines = if $in_dwd { $BASE_LINES_DWD } else { $BASE_LINES_WORLD }
    let plan = {
        extent: (radar-extent $lat $lon)
        recipe: ({relief: $BASE_RELIEF, lines: $lines, ink: $BASE_INK} | to nuon | hash sha256)
        relief: (wms-url $BASE_RELIEF $bbox false)
        lines: (wms-url $lines $bbox true)
        attribution: (if $in_dwd { $BASE_ATTRIBUTION_DWD } else { $BASE_ATTRIBUTION_WORLD })
    }
    assert ($plan.attribution | is-not-empty) "base-plan: the licence wants a name shown"
    assert ($plan.relief != $plan.lines) "base-plan: one request for both parts, the ink would be all lines"
    $plan
}

# A cached topography holds for its extent and recipe while its mask is on disk; anything else is a miss.
export def base-current [plan: record]: any -> any {
    let base = $in
    assert ($plan.extent != $plan.recipe) "base-current: the plan gives one hash for place and recipe"
    if ($base | describe -d).type != record or $base.ok? != true { return null }
    if $base.extent? == $plan.extent and $base.recipe? == $plan.recipe and ($base.file? | default "" | path exists) {
        $base
    }
}

# Folds relief and lines into one white mask whose alpha is the ink, each at its BASE_INK level.
export def base-ink [relief: path, lines: path, out: path]: nothing -> bool {
    assert ($relief | path exists) $"base-ink: no relief ($relief)"
    assert ($lines | path exists) $"base-ink: no lines ($lines)"
    assert ($out not-in [$relief $lines]) $"base-ink: ($out) is one of its own sources"
    let inks = [$BASE_INK.relief $BASE_INK.water $BASE_INK.lines]
    assert ($inks | all { $in > 0 and $in <= 1 }) $"base-ink: an alpha outside 0 to 1: ($inks | to nuon)"
    let args = [
        $relief -alpha off -write mpr:relief +delete
        "(" mpr:relief -colorspace gray -negate -level $BASE_INK.relief_level -evaluate multiply $BASE_INK.relief ")"
        # softened: Natural Earth's rivers are coarse at this zoom and stair-step without it
        "(" mpr:relief -fx $"b - r > ($BASE_INK.water_blue_over_red) ? ($BASE_INK.water) : 0" -blur $BASE_INK.water_blur ")"
        -compose lighten -composite
        "(" $lines -alpha extract -evaluate multiply $BASE_INK.lines ")" -compose lighten -composite
        -write mpr:ink +delete
        "(" mpr:relief -fill white -colorize 100 ")" mpr:ink -alpha off -compose copy-opacity -composite
        -define png:color-type=4 $out
    ]
    (^magick ...$args | complete).exit_code == 0
}

# The topography for a place, from the cache while its extent holds: one fetch per place, never on a timer.
export def base-for [lat: float, lon: float]: nothing -> record {
    let plan = base-plan $lat $lon
    let manifest = cache-path radar/base.json
    let cached = try { open --raw $manifest | from json } catch { null } | base-current $plan
    if $cached != null { return $cached }

    let radar_dir = cache-path radar
    let stage = $radar_dir | path join $"base-stage-(epoch-now)"
    rm -rf $stage
    try { dir-create $stage } catch { return (failure "cache unavailable") }
    let relief = $stage | path join relief.png
    let lines = $stage | path join lines.png
    let file = $radar_dir | path join $"base-($plan.extent | str substring 0..<16)-($plan.recipe | str substring 0..<8).png"
    assert ($file =~ $BASE_FILE) $"base-for: ($file) is never pruned"
    let fetched = [[url file]; [$plan.relief $relief] [$plan.lines $lines]] | par-each {|part| png-fetch $part.url $part.file $BASE_TIMEOUT }
    let made = ($fetched | all { $in }) and (base-ink $relief $lines $file)
    rm -rf $stage
    if not $made { return (failure "no topography") }
    assert ($file | path exists) $"base-for: magick reported ($file) made, it is not there"
    let reply = reply-publish {
        ok: true, file: $file, extent: $plan.extent, recipe: $plan.recipe, attribution: $plan.attribution
    } $manifest
    # prune only after publishing, a failed run keeps the live mask
    if $reply.ok { ls $radar_dir | where name =~ $BASE_FILE and name != $file | each { rm -f $in.name } }

    $reply
}

def field-get [lat0: float, lon0: float]: nothing -> record {
    assert ($FIELD_GRID > 1) $"field-get: a grid of ($FIELD_GRID) has no spacing"
    assert ($FIELD_COS_MIN > 0) $"field-get: ($FIELD_COS_MIN) lets the longitude step grow without bound at the poles"
    assert ($FIELD_MAX_AGE == $RADAR_MAX_AGE) $"field-get: ($FIELD_MAX_AGE) old wind over ($RADAR_MAX_AGE) old rain"
    let key = place-key $lat0 $lon0
    let cache = cache-path weather-field.json
    let cached = cache-load $cache $FIELD_MAX_AGE | reply-current $key
    if $cached != null { return $cached }

    let half_m = (radar-span-km $lat0) * 1000 / 2
    let dlat = $half_m / $METRES_PER_DEGREE_LAT
    let dlon = $half_m / ($METRES_PER_DEGREE_LAT * ([$FIELD_COS_MIN ($lat0 | math cos -d)] | math max))
    let steps = 0..<$FIELD_GRID | each { $in / ($FIELD_GRID - 1.0) }
    assert (($steps | last) == 1.0) $"field-get: the grid ends at ($steps | last) of the map"
    let points = $steps | each {|v| $steps | each {|u|
        {u: $u, v: $v, lat: ($lat0 + $dlat * (1 - 2 * $v)), lon: ($lon0 + $dlon * (2 * $u - 1))}
    } } | flatten
    assert (($points | length) == $FIELD_GRID * $FIELD_GRID) $"field-get: ($points | length) points in a grid of ($FIELD_GRID)"
    let query = {
        latitude: ($points.lat | each { into string --decimals 4 } | str join ",")
        longitude: ($points.lon | each { into string --decimals 4 } | str join ",")
        # msl, surface pressure would contour the terrain
        current: "wind_speed_10m,wind_direction_10m,pressure_msl"
        timezone: auto
    }
    let payload = try { http-fetch ($FIELD_URL + ($query | url build-query)) $FIELD_TIMEOUT | from json } catch { null }
    if $payload == null { return (failure "offline") }
    if ($payload | describe -d | get type) != list or ($payload | length) != ($points | length) {
        return (failure "unexpected response")
    }

    let cells = $points | zip $payload | each {|pair|
        let current = $pair.1.current? | default {}
        if $current.wind_speed_10m? != null and $current.wind_direction_10m? != null {
            let cell = {
                u: ($pair.0.u | math round -p 4)
                v: ($pair.0.v | math round -p 4)
                wind: ($current.wind_speed_10m | into float | math round -p 1)
                dir: (($current.wind_direction_10m | into float | math round) mod 360)
            }
            if $current.pressure_msl? == null { $cell } else {
                $cell | insert hpa ($current.pressure_msl | into float | math round -p 1)
            }
        }
    } | compact
    if ($cells | is-empty) { return (failure "no data") }
    assert (($cells | length) <= ($points | length)) $"field-get: ($cells | length) cells for ($points | length) points"

    let units = $payload.0.current_units? | default {}
    let pressures = $cells | get -o hpa | compact
    let out = {
        ok: true
        grid: $FIELD_GRID
        cells: $cells
        windUnits: ($units.wind_speed_10m? | default "km/h")
        pressureUnits: ($units.pressure_msl? | default "hPa")
        key: $key
    }
    let out = if ($pressures | is-empty) { $out } else {
        $out | insert pressureMin ($pressures | math min) | insert pressureMax ($pressures | math max)
    }

    reply-publish $out $cache
}

# "" is folded apart: `lines` drops a trailing empty line, which would shift every later text off its tokens.
export def area-tokens-map [texts: list<string>]: nothing -> record {
    assert ($AREA_WORDS_GENERIC == ($AREA_WORDS_GENERIC | str lowercase)) "area-tokens-map: a generic word in capitals never matches"
    let texts = $texts | uniq | where $it != ""
    let folded = $texts | str replace -ar '[\r\n]' " " | str join "\n" | ^uconv -x $AREA_FOLD_RULES | lines
    assert (($folded | length) == ($texts | length)) $"area-tokens-map: ($folded | length) folded of ($texts | length), tokens would shift"
    $texts | zip $folded | reduce -f {"": []} {|pair, map|
        let tokens = $pair.1 | str lowercase | str replace -ar '[^a-z0-9 ]+' " " | split row " "
            | where { ($in | str length) >= $AREA_TOKEN_LENGTH_MIN and $in not-in $AREA_WORDS_GENERIC } | uniq
        $map | upsert $pair.0 $tokens
    }
}

def polygon-contains [polygon: any, lat: float, lon: float]: nothing -> bool {
    let points = try {
        $polygon | default "" | into string | split row -r '\s+' | compact -e | each {|pair|
            let ab = $pair | split row ","
            if ($ab | length) != 2 { error make {msg: "pair"} }
            {y: ($ab.0 | into float), x: ($ab.1 | into float)}
        }
    } catch { return false }
    if ($points | length) < 4 { return false }
    $points | zip ($points | skip 1 | append $points.0) | reduce -f false {|edge, inside|
        let a = $edge.0
        let b = $edge.1
        let crosses = ($a.y > $lat) != ($b.y > $lat) and $b.y != $a.y
        if $crosses and $lon < $a.x + ($lat - $a.y) * ($b.x - $a.x) / ($b.y - $a.y) { not $inside } else { $inside }
    }
}

# Parameter values look like "2; yellow; Moderate".
def alert-awareness [info: record]: nothing -> record {
    $info.parameter? | default [] | reduce -f {level: 0, colour: "", kind: ""} {|parameter, acc|
        let value = $parameter.value? | default "" | into string
        let bits = $value | split row ";" | str trim
        match ($parameter.valueName? | default "" | into string | str lowercase) {
            awareness_level => {
                $acc
                | update level {|it| if $bits.0 =~ '^\d+$' { $bits.0 | into int } else { $it.level } }
                | update colour {|it| if ($bits | length) > 1 { $bits.1 | str lowercase } else { $it.colour } }
            }
            awareness_type => { $acc | update kind (if ($bits | length) > 1 { $bits.1 } else { $value }) }
            _ => $acc
        }
    }
}

def alert-info-pick [alert: record]: nothing -> any {
    let infos = $alert.info? | default []
    let english = $infos | where {|info|
        [$info.language?] | flatten | any { default "" | into string | str lowercase | str starts-with en }
    }
    $english | append $infos | get 0?
}

# A cached reply without the warnings that ended since it was written.
export def alerts-current [now: int]: any -> any {
    assert ($now > 0) $"alerts-current: ($now) keeps every warning"
    assert ($now <= $EPOCH_S_MAX) $"alerts-current: ($now) is no epoch in seconds, every warning would have ended"
    $in | upsert alerts { $in | where {|alert| $alert.endsAt == null or $alert.endsAt > $now } }
}

# The 0.1 degree cell a reverse geocode was made in, hashed so no coordinates reach disk.
export def place-key [lat: float, lon: float]: nothing -> string {
    $"($lat | math round -p 1),($lon | math round -p 1)" | hash sha256
}

# A cached place is the filtered {address} with the key of the cell it was geocoded in; anything else is a miss.
export def place-current [key: string]: any -> any {
    assert ($key =~ $PLACE_KEY) "place-current: the key is no hash, it could give the place away"
    let place = $in
    if ($place | describe -d).type == record and ($place | columns | sort) == [address key] and $place.key == $key {
        $place
    }
}

# A cached radar, field or alerts reply holds only for the cell it was made in; a keyless one is a miss.
export def reply-current [key: string]: any -> any {
    assert ($key =~ $PLACE_KEY) "reply-current: the key is no hash, a keyless reply could match"
    let reply = $in
    if ($reply | describe -d).type == record and $reply.key? == $key { $reply }
}

# The place's country and region names, empty until a geocode came through; a stale one stands in while offline.
def address-load [location: record, key: string]: nothing -> record {
    assert ($key =~ $PLACE_KEY) "address-load: the key is no hash and goes to disk"
    assert ($NOMINATIM_URL starts-with "https://") "address-load: the coordinates would travel in the clear"
    let kept = [country_code] ++ $ADDRESS_KEYS
    assert ($kept | all { $in !~ '^(road|house|postcode|suburb|neighbourhood|quarter)' }) $"address-load: keeps the street: ($kept | to nuon)"
    let place_cache = cache-path weather-place.json

    # a place from another cell, or a full reverse geocode cached before the filter, is a miss
    if (cache-load $place_cache $PLACE_MAX_AGE | place-current $key) == null {
        let url = {lat: $location.lat, lon: $location.lon} | format pattern $NOMINATIM_URL
        assert ($url !~ '[{}]') "address-load: a field of NOMINATIM_URL left unfilled"
        let body = http-fetch $url $PLACE_TIMEOUT [User-Agent $NOMINATIM_USER_AGENT]
        let parsed = if ($body | is-empty) { null } else { try { $body | from json } catch { null } }
        let addr = if ($parsed | describe -d | get type) == record { $parsed.address? | default {} } else { {} }
        let region = $kept | reduce --fold {} {|k, acc|
            let v = $addr | get -o $k
            if $v == null { $acc } else { $acc | insert $k $v }
        }
        if ($region | is-not-empty) { {address: $region, key: $key} | to json | file-save-atomic $place_cache }
    }

    let place = try { open --raw $place_cache | from json | place-current $key } catch { null }
    if ($place | describe -d | get type) == record { $place.address? | default {} } else { {} }
}

# The country's warnings as last fetched: a failed fetch leaves the cached ones in place, null when there are none.
def feed-load [slug: string]: nothing -> any {
    assert ($slug in ($FEED_SLUGS | values)) $"feed-load: meteoalarm has no feed ($slug)"
    assert ($FEED_TIMEOUT < $FEED_MAX_AGE) $"feed-load: a fetch of ($FEED_TIMEOUT) outlives its cache"
    let feed_cache = cache-path $"weather-alerts-feed-($slug).json"

    if (cache-load $feed_cache $FEED_MAX_AGE) == null {
        let body = http-fetch ({slug: $slug} | format pattern $FEED_URL) $FEED_TIMEOUT
        # http-fetch hands on an error's body too: only a warnings list, empty when all is calm, counts as the feed
        let warnings = try { $body | from json | get warnings } catch { null }
        if ($warnings | describe -d | get type) == list { $body | file-save-atomic $feed_cache }
    }

    try { open --raw $feed_cache | from json } catch { null }
}

def alerts-get []: nothing -> record {
    assert ($ALERT_LEVEL_MIN > 0) $"alerts-get: ($ALERT_LEVEL_MIN) lets in warnings that name no level"
    assert ($ALERTS_COUNT_MAX > 0) "alerts-get: every warning is cut off"
    assert ($FEED_SLUGS | columns | all { $in =~ '^[a-z]{2}$' }) "alerts-get: nominatim gives two lower case letters"
    let location = location-resolve
    if $location == null { return (failure "no location") }
    let lat = $location.lat | into float
    let lon = $location.lon | into float
    let key = place-key $lat $lon
    let cache = cache-path weather-alerts.json
    let cached = cache-load $cache $FEED_MAX_AGE | reply-current $key
    let current = if $cached != null { $cached | alerts-current (epoch-now) }
    if $current != null { return $current }

    let address = address-load $location $key
    if ($address.country_code? | is-empty) { return (failure "no region") }
    let slug = $FEED_SLUGS | get -o $address.country_code
    if $slug == null { return {ok: true, supported: false, alerts: [], countryOthers: 0} }

    let feed = feed-load $slug
    if ($feed | describe -d | get type) != record { return (failure "offline") }

    let infos = $feed.warnings? | default [] | each { alert-info-pick ($in.alert? | default {}) } | compact
    let address_texts = $ADDRESS_KEYS | each {|key| $address | get -o $key | default "" | into string }
    let area_texts = $infos | each { $in.area? | default [] | each { $in.areaDesc? | default "" | into string } }
    | flatten
    let tokens = area-tokens-map ($address_texts | append $area_texts)
    let mine = $address_texts | each {|text| $tokens | get -o $text | default [] } | flatten | uniq

    let candidates = $infos | each {|info|
        let scope = $info.area? | default [] | reduce -f "" {|area, scope|
            let polygons = [$area.polygon?] | flatten | compact -e
            let names = $tokens | get -o ($area.areaDesc? | default "" | into string) | default []
            if $scope == "here" or ($polygons | any { polygon-contains $in $lat $lon }) { "here" } else if (
                $mine | is-not-empty) and ($names | any { $in in $mine }) { "region" } else { $scope }
        }
        let ends_at = iso-to-epoch $info.expires?
        let awareness = alert-awareness $info
        if ($ends_at == null or $ends_at > (epoch-now)) and $awareness.level >= $ALERT_LEVEL_MIN {
            {info: $info, scope: $scope, ends_at: $ends_at} | merge $awareness
        }
    } | compact
    let alerts = $candidates | where scope != ""
    | insert key {|c| [($c.info.event? | default "" | into string) $c.level $c.scope] } | uniq-by key | each {|c|
        {
            event: ([$c.info.event? $c.kind "Weather warning"] | compact -e | first | into string
                | str substring ..<$ALERT_EVENT_LENGTH_MAX)
            severity: ($c.info.severity? | default "" | into string)
            urgency: ($c.info.urgency? | default "" | into string)
            certainty: ($c.info.certainty? | default "" | into string)
            level: $c.level
            colour: $c.colour
            kind: $c.kind
            scope: $c.scope
            startsAt: (iso-to-epoch ([$c.info.onset? $c.info.effective?] | compact -e | get 0?))
            endsAt: $c.ends_at
        }
    } | sort-by -c {|a, b|
        if $a.level != $b.level { $a.level > $b.level } else { $a.scope == "here" and $b.scope != "here" }
    }
    let levels = $alerts | each { $in.level }
    assert ($levels == ($levels | sort --reverse)) "alerts-get: the gravest warning is not first, it could be cut off"
    let scopes = $alerts | each { $in.scope } | uniq
    assert ($scopes | all { $in in [here region] }) $"alerts-get: a scope the panel has no word for: ($scopes | to nuon)"
    reply-publish {
        ok: true
        supported: true
        alerts: ($alerts | first $ALERTS_COUNT_MAX)
        countryOthers: ($candidates | where scope == "" | length)
        key: $key
    } $cache
}

# The radar frames, the wind and pressure field over them and the topography beneath, all for one resolved place.
def radar-all []: nothing -> record {
    let location = location-resolve
    if $location == null { return {radar: (failure "no location"), field: (failure "no location"), base: (failure "no location")} }
    let lat = $location.lat | into float
    let lon = $location.lon | into float
    let parts = [
        {|| {radar: (radar-get $lat $lon)} }
        {|| {field: (field-get $lat $lon)} }
        {|| {base: (base-for $lat $lon)} }
    ] | par-each {|part| do $part } | into record
    assert (($parts | columns | sort) == [base field radar]) $"radar-all: ($parts | columns | to nuon)"
    $parts
}

def main [command?: string] {
    let reply = match $command {
        forecast => (forecast-get)
        radar => (radar-all)
        alerts => { alerts-get | default [] alerts }
        _ => {
            print --stderr "usage: weather.nu forecast|radar|alerts"
            exit 2
        }
    }
    print ($reply | to json -r)
}
