#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [switch-run failure-raise]
use ../lib/state.nu [xdg file-trim]

const GRADING = path self ../../configs/desktop/color-grading/scripts/color-grading.py
const LOCATION = path self toggle-weather-location.nu
# desktop/color-grading's link writes the schedule here; its unit runs `schedule` at login and at each change
const SCHEDULE_UNIT = "color-grading-schedule"
const SCHEDULE_FIXED = '^(?<on>\d{2}:\d{2})-(?<off>\d{2}:\d{2})$'
# the sunrise equation (Wikipedia, "Sunrise equation"): J2000 epoch, the unix epoch as a julian date, refraction
const JULIAN_J2000 = 2451545.0
const JULIAN_UNIX_EPOCH = 2440587.5
const JULIAN_LEAP_FIX = 0.0008
const SUN_HORIZON_DEG = -0.833
const EARTH_TILT_DEG = 23.4397
const DAY_S = 86400
# how far a place's noon lies from the clock's: half a turn of the earth, a day's rounding and the equation of time
const TRANSIT_SHIFT_DAYS_MAX = 1.6

# the days the changes are computed for: yesterday's still holds this morning, tomorrow's is next after tonight; one
# more each way, since a location far from the clock's own zone has its sun up to a day and a half off
const DAY_OFFSETS = [-2 -1 0 1 2]

def julian-from [moment: datetime]: nothing -> float { ($moment | into int) / 1e9 / $DAY_S + $JULIAN_UNIX_EPOCH }
def julian-to [julian: float]: nothing -> datetime { ($julian - $JULIAN_UNIX_EPOCH) * $DAY_S * 1e9 | into int | into datetime }

# Sunrise and sunset of the local day `noon` falls on; a record of nulls in polar day ({up: true}) or night.
def sun-times [noon: datetime, lat: float, lon: float]: nothing -> record {
    let n = (julian-from $noon) - $JULIAN_J2000 + $JULIAN_LEAP_FIX | math ceil
    let mean = $n - $lon / 360
    let anomaly = 357.5291 + 0.98560028 * $mean | $in mod 360
    let center = 1.9148 * ($anomaly | math sin --degrees) + 0.02 * (2 * $anomaly | math sin --degrees) + 0.0003 * (3 * $anomaly | math sin --degrees)
    let longitude = $anomaly + $center + 180 + 102.9372 | $in mod 360
    let transit = $JULIAN_J2000 + $mean + 0.0053 * ($anomaly | math sin --degrees) - 0.0069 * (2 * $longitude | math sin --degrees)
    let declination = ($longitude | math sin --degrees) * ($EARTH_TILT_DEG | math sin --degrees) | math arcsin --degrees
    let overhead = ($lat | math sin --degrees) * ($declination | math sin --degrees)
    assert ($DAY_S * 1sec == 1day) $"sun-times: a day of ($DAY_S) s"
    assert (((julian-to (julian-from $noon)) - $noon | math abs) < 1sec) $"sun-times: ($noon) comes back from its julian date as another time"
    assert ($JULIAN_J2000 > $JULIAN_UNIX_EPOCH) "sun-times: 2000 is before 1970"
    assert (($transit - (julian-from $noon) | math abs) < $TRANSIT_SHIFT_DAYS_MAX) $"sun-times: the noon of ($noon) is another day's"
    assert (($declination | math abs) <= $EARTH_TILT_DEG + 0.001) $"sun-times: the sun stands at ($declination), past the tropic"
    let hour_cos = (($SUN_HORIZON_DEG | math sin --degrees) - $overhead) / (($lat | math cos --degrees) * ($declination | math cos --degrees))

    if $hour_cos > 1 { return {rise: null, set: null, up: false} }
    if $hour_cos < -1 { return {rise: null, set: null, up: true} }
    let hour = $hour_cos | math arccos --degrees
    {rise: (julian-to ($transit - $hour / 360)), set: (julian-to ($transit + $hour / 360)), up: null}
}

# Night light's changes around `now`, over DAY_OFFSETS, sorted: {at, on}. A polar day or night is one
# change at its local midnight.
def schedule-changes [schedule: string, now: datetime, coords: any]: nothing -> list<record> {
    let days = $DAY_OFFSETS | each {|offset| ($now | format date "%Y-%m-%d" | into datetime) + ($offset * 1day) }
    assert (($DAY_OFFSETS | math min) < 0) "schedule-changes: this morning has no change behind it"
    assert (($DAY_OFFSETS | math max) > 0) "schedule-changes: tonight has no change ahead of it"
    assert (($SCHEDULE_FIXED | parse --regex '<(?<name>\w+)>' | get name) == [on off]) $"schedule-changes: ($SCHEDULE_FIXED) swaps the two times"
    let fixed = $schedule | parse --regex $SCHEDULE_FIXED | get 0?

    let changes = if $fixed != null {
        $days | each {|day|
            let date = $day | format date "%Y-%m-%d"
            [{at: ($"($date) ($fixed.on)" | into datetime), on: true} {at: ($"($date) ($fixed.off)" | into datetime), on: false}]
        }
    } else {
        if $coords == null { error make {msg: "no weather location for the sun schedule: toggle-weather-location.nu set <lat> <lon>"} }
        $days | each {|day|
            let sun = sun-times ($day + 12hr) $coords.lat $coords.lon
            if $sun.up == null { [{at: $sun.rise, on: false} {at: $sun.set, on: true}] } else { [{at: $day, on: (not $sun.up)}] }
        }
    }

    let sorted = $changes | flatten | sort-by at
    assert (($sorted | first).at <= $now) $"schedule-changes: the first is at (($sorted | first).at), nothing says what holds at ($now)"
    assert (($sorted | last).at > $now) $"schedule-changes: the last was at (($sorted | last).at), no timer would run again after ($now)"
    $sorted
}

# What the schedule says now, since when, and when it next changes: {on, since, next}.
def schedule-plan [schedule: string, now: datetime, coords: any]: nothing -> record {
    let changes = schedule-changes $schedule $now $coords
    let last = $changes | where at <= $now | last
    let plan = {on: ($last.on? | default false), since: $last.at, next: ($changes | where at > $now | first | get at?)}
    assert ($plan.next != null) $"schedule-plan: ($schedule) ends at ($now)"
    $plan
}

def coords-parse [text: string]: nothing -> any {
    let parts = $text | split row "," | each { str trim }
    if ($parts | length) != 2 or ($parts | any { $in !~ '^[+-]?[0-9.]+$' }) { return null }
    {lat: ($parts.0 | into float), lon: ($parts.1 | into float)}
}

# The configured schedule's state for now, then a transient timer that runs this again at the next change. --now and
# --coords stand in for the clock and the weather location, --plan only prints what it would do, and --since leaves a
# state alone that no change was due for since then.
def "main schedule" [--now: string, --coords: string, --plan, --since: string] {
    assert ($LOCATION | path exists) $"schedule: ($LOCATION) moved, the sun needs a place"
    assert ("." not-in $SCHEDULE_UNIT) $"schedule: ($SCHEDULE_UNIT) is a unit's stem, its timer and service hang on it"
    let schedule = file-trim (xdg state color-grading schedule) off
    let moment = if $now == null { date now } else { $now | into datetime }

    if $schedule == off {
        if $plan { return ({on: null, next: null} | to json --raw) }
        ^systemctl --user stop $"($SCHEDULE_UNIT).timer" | complete | ignore
        return
    }

    let located = if $schedule != sun { null } else if $coords != null { coords-parse $coords } else {
        coords-parse (^$LOCATION coords | str trim)
    }
    let planned = schedule-plan $schedule $moment $located
    if $since != null and $planned.since < ($since | into datetime) { return }
    if $plan { return ($planned | select on next | update next { format date "%Y-%m-%dT%H:%M:%S%:z" } | to json --raw) }

    assert ($planned.next > $moment) $"schedule: a timer for ($planned.next) is already past, it would never fire"
    # armed before the switch, whose failure ends the script: the next change still comes. The timer elapsed or is
    # replaced; RemainAfterElapse=no unloads the next one once it fired
    ^systemctl --user stop $"($SCHEDULE_UNIT).timer" | complete | ignore
    (^systemd-run --user --quiet $"--unit=($SCHEDULE_UNIT)"
        $"--on-calendar=($planned.next | date to-timezone local | format date '%Y-%m-%d %H:%M:%S')"
        --timer-property=RemainAfterElapse=no | complete | failure-raise systemd-run)

    # only a change switches: a login whose state already matches gets no "Already off" toast
    let current = try { ^$GRADING get nightlight | str trim } catch { "unknown" }
    if ($current == on) != $planned.on or $current not-in [on off] { main (if $planned.on { "on" } else { "off" }) }
}

# Night light: get [--json] prints the state, on, off or toggle switches it, a bare call toggles; schedule runs the
# configured schedule (desktop/color-grading's nightlight_schedule).
def main [action: string = "toggle", --json] {
    assert ($GRADING | path exists) $"night light: ($GRADING) moved, this toggle still calls it there"

    switch-run {
        label: "Night light"
        is-on: {|| (^$GRADING get nightlight | str trim) == on }
        on: {|| ^$GRADING set nightlight on | complete | failure-raise color-grading }
        off: {|| ^$GRADING set nightlight off | complete | failure-raise color-grading }
    } $action --json=$json
}
