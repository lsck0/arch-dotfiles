#!/usr/bin/env -S nu --no-config-file
use std/assert
use lib.nu [
    DOT status-record status-print notify notify-failed session-state-get session-state-set state-file hyprland-instance option-value
    latest-run latest-superseded latest-want
]
use ../lib/platform.nu [monitors-live INTERNAL_PANEL]

const HYPRLAND = "desktop/hyprland"
# 1.67 is the 4K monitors' own setting (3840 / 1.67 = 2304 logical px wide)
const SCALES = ["1" "1.25" "1.5" "1.67" "2"]
const SCALE_TOLERANCE = 0.01
const SCALE_SETTLE = 400ms
# a press within this of the one before joins its burst: one save, a dot set of seconds, for all of them
const BURST_SETTLE = 800ms
const REFRESH_DECIMALS = 5
# a projector takes a moment to come on; the panel never goes off before it has
const ACTIVE_POLLS = 30
const ACTIVE_POLL = 100ms
const ARRANGEMENTS = {extend: "Extend", mirror: "Mirror", external: "External only", internal: "Notebook only"}
const RELATIONS = [left-of right-of above below]
# reapply brings these back, a kind it does not know would be lost
const KINDS = [layout scale]
const MODE = '^\d+x\d+@\d+(\.\d+)?$'
const POSITION = '^-?\d+x-?\d+$'
const SCALE = '^[0-9]+(\.[0-9]+)?$'
# what this toggle sets of hl.monitor's fields
const MONITOR_FIELDS = [output mode position scale mirror disabled]
const TRANSFORMS = 0..7
# a description that can stand in a lua string
const DESCRIPTION = '^[^"\\\n]+$'

def monitor-get [name: string]: nothing -> record {
    let monitor = monitors-live --all | where name == $name | get 0?
    if $monitor == null { error make {msg: $"no monitor ($name); toggle-monitor-scale.nu list lists them"} }
    $monitor
}

def monitor-is-active [monitor: record]: nothing -> bool {
    assert ("disabled" in $monitor) $"monitor-is-active: ($monitor.name?) comes from the list of active monitors alone"
    assert ("mirrorOf" in $monitor) $"monitor-is-active: ($monitor.name?) does not say whether it mirrors"
    not $monitor.disabled and $monitor.mirrorOf == "none"
}

def monitor-default []: nothing -> string {
    let active = monitors-live
    $active | where focused | get name.0? | default ($active | get name.0)
}

def scale-get [name: string]: nothing -> string { monitor-get $name | get scale | into string }

def mode-of [monitor: record]: nothing -> string {
    assert ($REFRESH_DECIMALS >= 2) $"mode-of: with ($REFRESH_DECIMALS) decimals 59.94 Hz is saved as another mode"
    let mode = $"($monitor.width)x($monitor.height)@($monitor.refreshRate | into string --decimals $REFRESH_DECIMALS)"
    assert ($mode =~ $MODE) $"mode-of: ($monitor.name) runs ($mode), hl.monitor takes no such mode"
    $mode
}

# A mode as hl.monitor takes it, `<w>x<h>@<hz>` without trailing zeros, from an availableModes entry or a saved mode.
export def mode-normalize [mode: string]: nothing -> string {
    let parsed = $mode | parse --regex '^(?<w>\d+)x(?<h>\d+)@(?<hz>\d+(\.\d+)?)(Hz)?$' | get --optional 0
    if $parsed == null { error make {msg: $"mode ($mode) is not <width>x<height>@<hz>"} }
    let hz = $parsed.hz | str replace --regex '(\.\d*?)0+$' '$1' | str replace --regex '\.$' ''
    let normal = $"($parsed.w)x($parsed.h)@($hz)"
    assert ($normal =~ $MODE) $"mode-normalize: ($mode) became ($normal)"
    assert ($normal !~ '\.\d*0$') $"mode-normalize: ($normal) keeps a trailing zero, two spellings of one mode differ"
    $normal
}

# The monitor's size in the layout's logical pixels: its mode over its scale, turned with its transform.
export def monitor-logical-size [monitor: record]: nothing -> record {
    assert ($monitor.scale > 0) $"monitor-logical-size: ($monitor.name?) has the scale ($monitor.scale), it is off"
    assert (($monitor.transform? | default 0) in $TRANSFORMS) $"monitor-logical-size: ($monitor.name?) is turned by ($monitor.transform?)"
    let width = $monitor.width / $monitor.scale | math round | into int
    let height = $monitor.height / $monitor.scale | math round | into int

    assert ($width > 0) $"monitor-logical-size: ($monitor.name?) is ($width) wide"
    assert ($height > 0) $"monitor-logical-size: ($monitor.name?) is ($height) high"
    # an odd transform turns the monitor a quarter
    if ($monitor.transform? | default 0) mod 2 == 1 { {width: $height, height: $width} } else { {width: $width, height: $height} }
}

# Where a monitor goes to sit beside another, edges touching, top or left edges aligned.
export def position-relative [monitor: record, other: record, relation: string]: nothing -> record {
    let size = monitor-logical-size $monitor
    let beside = monitor-logical-size $other

    let placed = match $relation {
        left-of => {x: ($other.x - $size.width), y: $other.y}
        right-of => {x: ($other.x + $beside.width), y: $other.y}
        above => {x: $other.x, y: ($other.y - $size.height)}
        below => {x: $other.x, y: ($other.y + $beside.height)}
        _ => { error make {msg: $"relation is one of ($RELATIONS | str join ', ')"} }
    }

    let gap_x = [($other.x - $placed.x - $size.width) ($placed.x - $other.x - $beside.width)] | math max
    let gap_y = [($other.y - $placed.y - $size.height) ($placed.y - $other.y - $beside.height)] | math max
    # hyprland turns an overlap away, and the pointer cannot cross a gap
    assert (([$gap_x $gap_y] | math max) == 0) $"position-relative: ($relation) leaves ([$gap_x $gap_y] | math max) px between the two"
    $placed
}

# Shifts the whole layout so its top left corner is 0x0: a monitor placed left of or above the origin moves the rest.
export def positions-normalize [placed: list<record>]: nothing -> list<record> {
    if ($placed | is-empty) { return [] }

    let dx = $placed.x | math min
    let dy = $placed.y | math min

    let moved = $placed | each {|p| $p | merge {x: ($p.x - $dx), y: ($p.y - $dy)} }
    assert (($moved.x | math min) == 0) $"positions-normalize: the layout starts at x ($moved.x | math min)"
    assert (($moved.y | math min) == 0) $"positions-normalize: the layout starts at y ($moved.y | math min)"
    $moved
}

# What a monitor is saved as: a notebook meets another one on the same port every day, so there an external one goes by
# its description, unless two share it. On a desktop, and for the panel, by its port.
export def monitor-key [monitor: record, live: list<record>]: nothing -> string {
    let description = $monitor.description? | default ""
    let travels = $monitor.name !~ $INTERNAL_PANEL and ($live | any { $in.name =~ $INTERNAL_PANEL })
    let same = $live | where { ($in.description? | default "") == $description } | length
    let key = if $travels and $description =~ $DESCRIPTION and $same == 1 { $"desc:($description)" } else { $monitor.name }
    assert ($key != "") "monitor-key: hyprland's rule for every monitor"
    assert ($key !~ '["\\\n]') $"monitor-key: ($key) ends its own quote in lua"
    $key
}

# The saved list with the entry of each connected monitor under its port's name, as the changes name them.
def entries-by-name [saved: list<record>, live: list<record>]: nothing -> list<record> {
    let keys = $live | each {|m| {key: (monitor-key $m $live), name: $m.name} }
    let known = $saved | where {|s| $keys | any { $in.key == $s.output } } | get output
    # a port's entry from before the description was used gives way to it
    let old = $keys | where { $in.key in $known and $in.key != $in.name } | get name
    let named = $saved | where $it.output not-in $old | each {|s|
        $s | update output ($keys | where key == $s.output | get name.0? | default $s.output)
    }
    assert (($named.output? | default [] | uniq | length) == ($named | length)) $"entries-by-name: a monitor twice in ($named | to nuon)"
    $named
}

def monitors-persisted []: nothing -> list<record> {
    let saved = option-value $HYPRLAND monitors | default []
    assert ($saved | all { "output" in $in }) "monitors-persisted: a saved monitor names no output"
    $saved
}

# The saved mode and position of a monitor, else hyprland_monitors.lua's: highrr can take a 4K TV down to 1080p.
def persisted-of [name: string]: nothing -> record {
    let found = entries-by-name (monitors-persisted) (monitors-live --all) | where output == $name
    assert (($found | length) <= 1) $"persisted-of: ($name) is saved ($found | length) times, hyprland takes the last"
    let saved = $found | get --optional 0
    assert ($saved.mode? != "") $"persisted-of: the mode of ($name) is saved as nothing"
    {mode: ($saved.mode? | default preferred), position: ($saved.position? | default auto)}
}

def monitor-entry [monitor: record]: nothing -> record {
    let position = $"($monitor.x)x($monitor.y)"
    assert ($position =~ $POSITION) $"monitor-entry: ($monitor.name) sits at ($position), no whole pixel"
    assert ($monitor.name != "") "monitor-entry: an output without a name is hyprland's rule for every monitor"
    {output: $monitor.name, mode: (mode-of $monitor), position: $position, scale: $monitor.scale}
}

# Merges each change ({output, ...fields}) into that output's saved hl.monitor; an unsaved one starts from live.
export def monitors-merge [saved: list<record>, live: list<record>, changes: list<record>]: nothing -> list<record> {
    assert ($changes | all { "output" in $in }) "monitors-merge: a change that names no monitor"
    let merged = $changes | reduce --fold $saved {|change, acc|
        let entry = $acc | where output == $change.output | get --optional 0
            | default (monitor-entry ($live | where name == $change.output | first))
        $acc | where output != $change.output | append ($entry | merge $change)
    } | sort-by output

    let outputs = $merged | each { $in.output }
    let changed = $changes | each { $in.output }
    assert (($outputs | uniq | length) == ($outputs | length)) $"monitors-merge: a monitor is saved twice: ($outputs | str join ', ')"
    assert ($saved | all { $in.output in $outputs }) $"monitors-merge: a saved monitor is gone from ($outputs | str join ', ')"
    assert ($saved | all {|s| $s.output in $changed or $s in $merged }) "monitors-merge: a monitor nobody touched has changed"
    $merged
}

def persisted-update [changes: list<record>]: nothing -> nothing {
    let live = monitors-live --all
    let updated = monitors-merge (entries-by-name (monitors-persisted) $live) $live $changes | each {|entry|
        let monitor = $live | where name == $entry.output | get --optional 0
        if $monitor == null { $entry } else { $entry | update output (monitor-key $monitor $live) }
    } | sort-by output
    assert ($changes | all { $in | columns | all { $in in $MONITOR_FIELDS } }) $"persisted-update: a field hl.monitor has not: ($changes | to nuon)"
    assert ($updated | all { "mode" in $in }) "persisted-update: a monitor without a mode starts in hyprland's own pick"
    assert ($updated | all { "position" in $in }) "persisted-update: a monitor without a position moves at the next login"
    ^nu --no-config-file $DOT set --machine $"($HYPRLAND).monitors" ($updated | to json --raw)
}

# In saved order, as they ran live: else a scale saved before a mirror would undo it.
def "main reapply" [] {
    assert (($KINDS | uniq | length) == ($KINDS | length)) $"reapply: a kind twice in ($KINDS | str join ', ')"
    let saved = $KINDS | each {|kind| glob (state-file $"monitor-*-($kind)" --volatile) } | flatten
        | sort-by {|file| ls --directory $file | get 0.modified }
        | each { session-state-get ($in | path basename) } | compact

    assert ($saved | all { $in | str starts-with "hl.monitor(" }) $"reapply: hyprland would evaluate something else: ($saved | str join '; ')"
    # a scale expression re-enables its output: a monitor turned off (lid closed) goes off again last
    for expr in ($saved ++ ($saved | where { $in =~ 'disabled = true' })) { ^hyprctl eval $expr o> /dev/null }
}

def lua-monitor [fields: record]: nothing -> string {
    let names = $fields | columns
    let texts = $fields | values | where { ($in | describe) == string }
    assert ("output" in $names) $"lua-monitor: the rule would hold for every monitor: ($fields | to nuon)"
    assert ($names | all { $in in $MONITOR_FIELDS }) $"lua-monitor: a field hl.monitor has not: ($names | str join ', ')"
    assert ($texts | all { $in !~ '["\\\n]' }) $"lua-monitor: a value ends its own quote: ($texts | str join ', ')"
    assert ($fields | values | all { ($in | describe) in [string int float bool] }) $"lua-monitor: lua has no form for a value of ($fields | to nuon)"
    let body = $fields | items {|key, value|
        $"($key) = (if ($value | describe) == string { $'"($value)"' } else { $value | into string })"
    }

    $"hl.monitor\({ ($body | str join ', ') }\)"
}

# Runs one hl.monitor and keeps it, per output and kind, for reapply.
def monitor-eval [kind: string, fields: record]: nothing -> nothing {
    assert ($kind in $KINDS) $"monitor-eval: reapply brings back no ($kind)"
    let live = monitors-live --all
    let key = monitor-key ($live | where name == $fields.output | first) $live
    let expr = lua-monitor ($fields | update output $key)
    assert ($expr !~ "\n") $"monitor-eval: a kept expression is one line, not ($expr)"
    let reply = ^hyprctl eval $expr | complete

    if $reply.stdout !~ ok { error make {msg: $"hyprctl rejected ($expr): ($reply.stdout)($reply.stderr)"} }

    session-state-set $"monitor-($key | str replace --all --regex '[^A-Za-z0-9-]' _)-($kind)" $expr
}

# The monitor as it runs with some fields changed, saved as a scale: a later one replaces it.
def geometry-apply [monitor: record, fields: record]: nothing -> nothing {
    assert ($fields | is-not-empty) $"geometry-apply: nothing to change on ($monitor.name)"
    assert ("output" not-in $fields) $"geometry-apply: ($monitor.name)'s geometry would go to ($fields.output?)"
    monitor-eval scale (monitor-entry $monitor | merge $fields)
}

def scale-apply [name: string, scale: string]: nothing -> nothing {
    assert ($scale =~ $SCALE) $"scale-apply: ($scale) for ($name) went past scale-check"
    geometry-apply (monitor-get $name) {scale: ($scale | into float)}
}

def scale-set [name: string, scale: string]: nothing -> nothing {
    assert ($SCALE_SETTLE > 0sec) "scale-set: the scale is read back before hyprland has rounded it"
    assert (($SCALES | length) >= 2) "scale-set: a press has no other scale"
    let steps = $SCALES | into float | window 2 | each { $in.1 - $in.0 }
    assert ($SCALE_TOLERANCE < ($steps | math min)) $"scale-set: within ($SCALE_TOLERANCE) two of the scales are the same one"
    scale-apply $name $scale
    sleep $SCALE_SETTLE

    let applied = scale-get $name
    let scale = if (($applied | into float) - ($scale | into float) | math abs) < $SCALE_TOLERANCE {
        $scale
    } else {
        print --stderr $"hyprland adjusted the scale to ($applied) \(asked for ($scale)\); persisting the real value"
        $applied
    }

    persisted-update [{output: $name, scale: ($scale | into float)}]
    notify "Monitor scale" $"($name) at ($scale)x"
}

# Each press scales live at once and saves through latest-run: a burst saves its last scale once.
def scale-press [name: string, scale: string]: nothing -> nothing {
    scale-apply $name $scale
    latest-run "Monitor scale" $"($name) ($scale)" _set $name $scale
}

def "main _set" [name: string, scale: string] {
    assert ($BURST_SETTLE > $SCALE_SETTLE) $"_set: a press after ($BURST_SETTLE) reads a scale hyprland has not settled"
    assert ($scale =~ $SCALE) $"_set: ($scale) went past scale-check"
    if not (latest-superseded --settle $BURST_SETTLE) { scale-set $name $scale }
}

def "main layout" [name: string, action: string, source: string = ""] {
    let monitor = monitor-get $name
    let scale = if $monitor.scale > 0 { $monitor.scale | into string } else { "auto" }
    let active = monitors-live --all | where { monitor-is-active $in }

    let fields = match $action {
        extend => (persisted-of $name | merge {scale: $scale, disabled: false, mirror: ""})
        off => {
            if ($active | where name != $name | is-empty) { error make {msg: "refusing to disable the last active monitor"} }
            {disabled: true}
        }
        mirror => {
            if $source in ["" $name] { error make {msg: $"mirror needs a source other than ($name)"} }
            if $source not-in $active.name {
                error make {msg: $"mirror source ($source) is not an active, unmirrored monitor"}
            }
            {mode: (persisted-of $name).mode, position: auto, scale: $scale, disabled: false, mirror: $source}
        }
        _ => { error make {msg: "layout action is one of extend, off, mirror"} }
    }

    assert ("output" not-in $fields) $"layout: ($action) on ($name) would go to ($fields.output?)"
    assert ($fields.mirror? != $name) $"layout: ($name) would mirror itself"
    assert ("disabled" in $fields) $"layout: ($action) leaves open whether ($name) is on"
    monitor-eval layout ({output: $name} | merge $fields)
}

# Turns on what is off or mirrored, and waits until all of them show their own picture.
def monitors-extend [names: list<string>]: nothing -> nothing {
    assert ($names | is-not-empty) "monitors-extend: nothing would be left on"
    assert ($ACTIVE_POLLS > 0) "monitors-extend: the other screens go off without a look at these"
    let missing = {|| let on = monitors-live --all | where { monitor-is-active $in } | get name; $names | where $it not-in $on }
    for name in (do $missing) { main layout $name extend }

    for _ in 1..$ACTIVE_POLLS {
        if (do $missing | is-empty) { return }
        sleep $ACTIVE_POLL
    }
    let dark = do $missing
    if ($dark | is-not-empty) { error make {msg: $"($dark | str join ', ') did not come on"} }
}

# The notebook's panel and every external screen at once; what shows the picture comes on before anything goes off.
def "main arrange" [arrangement: string] {
    if $arrangement not-in $ARRANGEMENTS { error make {msg: $"arrangement is one of ($ARRANGEMENTS | columns | str join ', ')"} }
    let names = monitors-live --all | get name
    let internal = $names | where $it =~ $INTERNAL_PANEL
    let external = $names | where $it !~ $INTERNAL_PANEL
    if ($internal | is-empty) or ($external | is-empty) { error make {msg: "needs a built-in panel and an external screen"} }

    try {
        match $arrangement {
            extend => { monitors-extend ($internal ++ $external) }
            mirror => {
                monitors-extend $internal
                for name in $external { main layout $name mirror $internal.0 }
            }
            external => {
                monitors-extend $external
                for name in $internal { main layout $name off }
            }
            internal => {
                monitors-extend $internal
                for name in $external { main layout $name off }
            }
        }
    } catch {|err|
        notify-failed "Screens" $err.msg --to ($ARRANGEMENTS | get $arrangement)
        exit 1
    }
}

def monitor-active [name: string]: nothing -> record {
    let monitor = monitor-get $name
    if not (monitor-is-active $monitor) { error make {msg: $"($name) is off or mirrored: extend it first"} }
    $monitor
}

# A new mode can leave the scale not dividing it: hyprland then picks a near one, which is what gets saved.
def "main mode" [name: string, mode: string] {
    let monitor = monitor-active $name
    let mode = mode-normalize $mode

    if $mode not-in ($monitor.availableModes | each { mode-normalize $in }) {
        error make {msg: $"($name) has no mode ($mode)"}
    }

    assert ($monitor.scale > 0) $"mode: ($name) is on with the scale ($monitor.scale)"
    geometry-apply $monitor {mode: $mode}
    sleep $SCALE_SETTLE
    persisted-update [{output: $name, mode: $mode, scale: (monitor-get $name).scale}]
    notify "Monitor mode" $"($name) at ($mode) Hz"
}

def "main position" [name: string, relation: string, other: string] {
    if $name == $other { error make {msg: "a monitor is placed beside another one"} }

    let monitor = monitor-active $name
    let target = monitor-active $other
    let moved = position-relative $monitor $target $relation
    let active = monitors-live --all | where { monitor-is-active $in }

    let placed = $active | each {|m| if $m.name == $name { {name: $name} | merge $moved } else { $m | select name x y } }
        | positions-normalize $in
    let own = $placed | where name == $name | first
    let beside = $placed | where name == $other | first
    assert (($placed | length) == ($active | length)) $"position: ($active | length) monitors are on, ($placed | length) are placed"
    assert ($own.x - $beside.x == $moved.x - $target.x) $"position: ($name) slid sideways along ($other)"
    assert ($own.y - $beside.y == $moved.y - $target.y) $"position: ($name) slid up or down along ($other)"
    let changed = $placed | where {|p| $active | where name == $p.name and x == $p.x and y == $p.y | is-empty }

    for p in $changed { geometry-apply ($active | where name == $p.name | first) {position: $"($p.x)x($p.y)"} }
    persisted-update ($changed | each {|p| {output: $p.name, position: $"($p.x)x($p.y)"} })

    notify "Monitor layout" $"($name) ($relation | str replace '-' ' ') ($other)"
}

def scale-check [scale: string]: nothing -> nothing {
    assert ($SCALES | all { $in =~ $SCALE }) $"scale-check: it refuses one of ($SCALES | str join ', ')"
    if $scale !~ $SCALE { error make {msg: "scale must be a number"} }
}

def "main get" [monitor?: string, --json] {
    # outside a Hyprland session (WSL, a tty, the server) there is no monitor to scale: hidden
    if (hyprland-instance) == "" { return (status-print (status-record "Monitor scale" none --available=false) $json) }

    let monitor = $monitor | default (monitor-default)
    let scale = scale-get $monitor
    assert (($SCALES | into float) == ($SCALES | into float | sort)) $"get: the scales are not in order: ($SCALES | str join ', ')"
    assert (($SCALES.0 | into float) == 1) $"get: the bar shows ($SCALES.0) as off, that is no plain scale"
    let shown = $scale | into float | math round --precision 2

    status-print (status-record "Monitor scale" $scale --text $"($monitor) ($shown)x" --states $SCALES) $json
}

def "main list" [] {
    let rows = monitors-live | each {|m| $"($m.name)\t(mode-of $m)\t($m.scale)" }
    print ($rows | str join "\n")
}

def "main set" [scale: string, monitor?: string] { scale-check $scale; scale-press ($monitor | default (monitor-default)) $scale }
def "main live" [scale: string, monitor?: string] { scale-check $scale; scale-apply ($monitor | default (monitor-default)) $scale }

# the next scale after the one a burst in flight aims at, else after the monitor's own
def "main toggle" [] {
    let monitor = monitor-default
    assert (" " not-in $monitor) $"toggle: a press is stored as name and scale, ($monitor) breaks in two"
    let pending = latest-want | default "" | parse "{name} {scale}" | where name == $monitor | get scale.0?
    let current = $pending | default (scale-get $monitor) | into float
    let next = $SCALES | where ($it | into float) > $current + $SCALE_TOLERANCE | get 0? | default $SCALES.0
    assert ($next =~ $SCALE) $"toggle: ($next) is no scale"
    assert (($next | into float) > $current or $next == $SCALES.0) $"toggle: from ($current) down to ($next), past the smallest"
    scale-press $monitor $next
}

# Monitor scale: get [--json], list, set, live (unsaved), toggle, mode, position, layout and arrange (this session); bare: get
def main [] { main get }
