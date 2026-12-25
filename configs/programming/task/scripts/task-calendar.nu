#!/usr/bin/env -S nu --no-config-file
# Agenda events from the homelab calendar; no-op without ~/.config/task/calendar.env.

const REPO = path self | path expand | path dirname --num-levels 5
use std/assert
use ($REPO | path join scripts lib state.nu) [env-file-load xdg]

const ENV_FILE = ($nu.home-dir | path join .config task calendar.env)
# the last good answer, served while the feed is unreachable so the agenda keeps its events
const CACHE_FILE = "task-calendar/events.json"
# the feed's one-day views, today first; the agenda shows this many days
const VIEWS = ["day.json" "day-next.json" "day-after-next.json"]
const FEED_PERIOD = 15min
# an answer older than three periods counts as stale
const FEED_STALE_AFTER = 45min
const FETCH_TIMEOUT_S = 10
# an unreachable lab fails the fetch after this instead of FETCH_TIMEOUT_S
const CONNECT_TIMEOUT_S = 3

# The VIEWS' days from today, each with its date and its weekday as the feed names it (English, whatever LC_TIME says).
def view-days []: nothing -> list<record> {
    # from noon: a day the clock changes on has 23 or 25 hours, which from midnight repeats or skips a date
    let noon = (date now | format date "%F" | into datetime) + 12hr
    let days = 0..<($VIEWS | length) | each {|offset| $noon + ($offset * 1day) }
        | each {|d| {date: ($d | format date "%F"), weekday: (with-env {LC_ALL: C} { $d | format date "%A" })} }

    assert equal ($days.date | uniq | length) ($VIEWS | length) $"task-calendar: ($VIEWS | length) views for the days ($days.date | str join ' ')"
    assert ($days.weekday | all { $in =~ '^[A-Z][a-z]+day$' }) $"task-calendar: the feed names no day ($days.weekday | str join ' ')"
    $days
}

# A timed event's local start date; the feed gives starts with the source's own offset.
def start-date [event: record]: nothing -> string {
    try { $event.start | into datetime | date to-timezone local | format date "%F" } catch { $event.start | str substring 0..9 }
}

# Whether an event shows on `date`: all-day ones on each covered day, timed ones on their start day or still running.
def event-on-day [event: record, date: string, today: string]: nothing -> bool {
    # both are compared as strings with the event's dates
    assert ($date =~ '^\d{4}-\d\d-\d\d$') $"task-calendar: ($date) does not sort as a date"
    assert ($today =~ '^\d{4}-\d\d-\d\d$') $"task-calendar: today is ($today), which does not sort as a date"

    if $event.all_day? == true {
        let start = $event.start | str substring 0..9
        let end = $event.end? | default "" | str substring 0..9
        return ($start == $date or ($start <= $date and $date < $end))
    }

    let start = start-date $event
    let running = $date == $today and $start < $date and (try { ($event.end | into datetime) > (date now) } catch { false })
    $start == $date or $running
}

# Events over `days`, each on its first day; a day whose view failed takes its events from `fallback` (the cache).
def days-events [days: list<record>, views: list<record>, fallback: list<record>]: nothing -> list<record> {
    let today = date now | format date "%F"
    assert equal ($days.date | sort) $days.date "task-calendar: an event would show on a later day than its first"
    assert (($views | length) <= ($days | length)) $"task-calendar: ($views | length) views for ($days | length) days"

    $days | each {|day|
        let view = $views | where {|v| $v.day?.date? == $day.date } | get --optional 0
        let events = if $view == null { $fallback } else { $view.day.events }
        $events | where {|e| event-on-day $e $day.date $today }
        | each {|e| $e | upsert day $day.weekday | upsert today ($day.date == $today) }
    } | flatten | uniq-by source summary start
}

# Events over the VIEWS' days; `stale` and `as_of` are set when today's come from the cache, not a fresh feed answer.
def "main events" [] {
    assert ($CONNECT_TIMEOUT_S < $FETCH_TIMEOUT_S) "task-calendar: an unreachable lab is waited for as long as a slow one"
    assert ($FEED_STALE_AFTER > $FEED_PERIOD) $"task-calendar: a feed ($FEED_STALE_AFTER) old is a fresh one, it changes every ($FEED_PERIOD)"
    assert ($FETCH_TIMEOUT_S * 1sec < $FEED_PERIOD) "task-calendar: a fetch may outlast the answer it waits for"
    assert equal ($VIEWS | uniq) $VIEWS "task-calendar: one view would answer for two days"
    # open parses the cache by its extension
    assert ($CACHE_FILE | str ends-with ".json") $"task-calendar: ($CACHE_FILE) is never read back as events"

    let feed = env-file-load $ENV_FILE | get --optional CALENDAR_FEED
    if $feed == null { print '{"events":[]}'; return }
    let cache = xdg cache $CACHE_FILE
    let cached = try { open $cache | get events } catch { [] }
    let days = view-days

    let views = $VIEWS | par-each --keep-order {|name|
        let url = $"($feed | str trim --right --char '/')/($name)"
        # the url holds the device's feed token: on stdin as curl config, never in argv where any uid reads /proc
        let config = $"url = ($url | to json)\n"
        let fetch = [-sSf --connect-timeout $CONNECT_TIMEOUT_S --max-time $FETCH_TIMEOUT_S -K -]
        assert equal ($config | lines | length) 1 "task-calendar: the feed's address brings curl options of its own"

        try { $config | ^curl ...$fetch | from json } catch { null }
    } | compact

    let events = days-events $days $views $cached
    # just past midnight the feed's day.json can still be yesterday: views are matched to days by their own date
    let today_view = $views | where {|v| $v.day?.date? == $days.0.date } | get --optional 0

    if $today_view == null {
        # today's events are the cache's: it stays as it is, so its age stays the age of the last good answer
        let as_of = try { ls $cache | get 0.modified | format date "%+" } catch { null }
        {events: $events, stale: true, as_of: $as_of} | to json --raw | print
        return
    }

    mkdir ($cache | path dirname)
    {events: $events} | to json --raw | save --force $cache
    let generated = try { $today_view.generated_at | into datetime } catch { null }
    let stale = $generated != null and ((date now) - $generated) > $FEED_STALE_AFTER

    {events: $events, stale: $stale, as_of: (if $stale { $today_view.generated_at } else { null })} | to json --raw | print
}

def main [] { help main }
