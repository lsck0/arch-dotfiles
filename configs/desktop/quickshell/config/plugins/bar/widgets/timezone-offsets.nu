#!/usr/bin/env -S nu --no-config-file

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join ../../../scripts/lib/shell.nu) [epoch-now prefs-load]

# clock_zones in mod.nu, through prefs.json; a missing file keeps these (desktop.test.nu holds them to the default)
export const ZONES_DEFAULT = [
    "NA West=America/Los_Angeles" "NA Central=America/Chicago" "NA East=America/New_York" "UK=Europe/London"
    "Central EU=Europe/Berlin" "NZ=Pacific/Auckland" "JP=Asia/Tokyo"
]
const WINDOW_H = 25
const STEP_S = 3600
# every zone in use lies between these, in steps of a quarter hour
const OFFSET_S_RANGE = [-43200 50400]
const OFFSET_STEP_S = 900

def offset-at [unix_s: int, iana: string]: nothing -> int {
    let z = $unix_s * 1_000_000_000 | into datetime | date to-timezone $iana | format date "%z"
        | parse -r '(?<sign>[+-])(?<h>\d\d)(?<m>\d\d)' | first
    let seconds = ($z.h | into int) * 3600 + ($z.m | into int) * 60
    let offset = if $z.sign == "-" { 0 - $seconds } else { $seconds }
    assert ($offset >= $OFFSET_S_RANGE.0) $"offset-at: ($iana) at ($offset)s"
    assert ($offset <= $OFFSET_S_RANGE.1) $"offset-at: ($iana) at ($offset)s"
    assert ($offset mod $OFFSET_STEP_S == 0) $"offset-at: ($iana) at ($offset)s, no quarter hour"
    $offset
}

# "label=Area/City" or a bare zone, labelled by its city; an unknown zone is left out
export def zones-parse [entries: list<string>]: nothing -> table<zone: string, iana: string> {
    let zones = $entries | each {|entry|
        let parts = $entry | split row "=" | each { str trim }
        let iana = $parts | last
        let label = if ($parts | length) > 1 { $parts | first } else { $iana | split row "/" | last | str replace --all "_" " " }
        let known = try { date now | date to-timezone $iana | ignore; true } catch { false }
        if $known and $iana != "" { {zone: $label, iana: $iana} }
    } | compact
    assert (($zones | length) <= ($entries | length)) $"zones-parse: ($zones | length) zones of ($entries | length) entries"
    assert ($zones | all {|z| not ($z.iana | str contains "=") }) $"zones-parse: a label left in a zone: ($zones | to nuon)"
    $zones
}

def zones-load []: nothing -> list<string> {
    let zones = prefs-load | get --optional clockZones
    if ($zones | describe) =~ '^list' { $zones | each { into string } } else { $ZONES_DEFAULT }
}

def main [] {
    let start = ((epoch-now) // $STEP_S - $WINDOW_H) * $STEP_S
    assert ($start mod $STEP_S == 0) $"timezone-offsets: the samples start off the hour, at ($start)"
    assert ($WINDOW_H > 24) $"timezone-offsets: ($WINDOW_H)h leave the far side of the date line uncovered"
    zones-parse (zones-load) | each {|z|
        let samples = 0..(2 * $WINDOW_H) | each {|i|
            let at = $start + $i * $STEP_S
            {fromMs: ($at * 1000), offsetSec: (offset-at $at $z.iana)}
        }
        let spans = $samples | enumerate | where {|s|
            $s.index == 0 or $s.item.offsetSec != ($samples | get ($s.index - 1) | get offsetSec)
        } | get item
        assert ($spans.0.fromMs == $start * 1000) $"timezone-offsets: ($z.iana) starts at ($spans.0.fromMs)"
        {zone: $z.zone, spans: $spans}
    } | to json -r | print
}
