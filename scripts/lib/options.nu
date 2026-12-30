# Option resolution: default < detected < platform < profile; root never sees the profile.

use std/assert
use state.nu [save-atomic]

const SPEC_KEYS = [type default doc label group choices choice_labels ordered pattern min max step apply scope toggle editor]
# the settings window's editors an option asks for: monitors (a field row per connected output), outputs (a choice of them)
const OPTION_EDITORS = [monitors outputs]
const SPEC_REQUIRED = [type default doc]
const OPTION_APPLY = [live relink relogin reboot]
const OPTION_SCOPE = [machine user]
const OPTION_APPLY_DEFAULT = "relink"
const OPTION_SCOPE_DEFAULT = "machine"
export const OPTION_ENABLE = "enable"
# a machine without a platform of its own keeps its platform and options files here, root's
export const ROOT_OPTIONS_DIR = "/etc/dotfiles/"
# a platform's or profile's option values sit beside its file: <name>.nuon has <name>.options.nuon
const OPTIONS_SUFFIX = ".options.nuon"
# what dot set names an option: its module, then the key after the last dot
export const OPTION_TARGET = '^(?<mod>.+)\.(?<key>[a-z][a-z0-9_]*)$'
const NUON_INDENT = 4
const NUON_QUOTES = ['"' "'"]
const NUON_OPEN = ["{" "["]
const NUON_CLOSE = ["}" "]"]
# no string value holds one: a newline or other control character would start a line or section of its own in the
# ini, conf or env file the value lands in
const OPTION_TEXT_CONTROL = '[\x00-\x1f\x7f]'
# nor a path value a quote or backslash: a config file holds a path in quotes, where one would end the value early or
# escape its closing quote, and the rest of the line would be read as options of its own
const OPTION_PATH_QUOTE = '["\\]'
const OPTION_INT_TEXT = '^[-+]?[0-9]+$'
# nan and inf too, so the check names them as no finite number
const OPTION_FLOAT_TEXT = '^[-+]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][-+]?[0-9]+)?$|^[-+]?inf$|^(?i:nan)$'

const LAYER_SOURCES = [detected platform profile]
# The options file beside a platform or profile file.
export def options-file-beside [file: path]: nothing -> path {
    assert ($file | str ends-with ".nuon") $"options-file-beside: ($file) is no nuon file"
    assert (not ($file | str ends-with $OPTIONS_SUFFIX)) $"options-file-beside: ($file) is an options file itself"
    let p = $file | path parse
    $p.parent | path join $"($p.stem)($OPTIONS_SUFFIX)"
}

# A dir's options files, sorted.
export def options-files [dir: path]: nothing -> list<path> {
    assert ($dir | str starts-with "/") $"options-files: glob would read ($dir) from the working directory"
    glob ($dir | path join $"*($OPTIONS_SUFFIX)") | sort
}

# An options file's values, {} for a missing one or one holding nothing but blanks and comments.
export def options-read [file: path]: nothing -> record {
    assert ($file | str ends-with "options.nuon") $"options-read: ($file) is no options file"
    if not ($file | path exists) or (open --raw $file | nuon-blank) { {} } else { open $file }
}

# Whether a nuon text holds no value, only blanks and comments: from nuon refuses one.
def nuon-blank []: string -> bool {
    lines | all {|line| $line =~ '^\s*(#.*)?$' }
}

# The platform or profile file an options file sits beside.
export def options-owner [file: path]: nothing -> path {
    assert ($file | str ends-with $OPTIONS_SUFFIX) $"options-owner: ($file) does not end in ($OPTIONS_SUFFIX)"
    let owner = $"($file | str substring 0..<(($file | str length) - ($OPTIONS_SUFFIX | str length))).nuon"
    assert equal (options-file-beside $owner) $file "options-owner: another file's options"
    $owner
}

# A dir's *.nuon files, their options files left out, sorted.
export def nuon-files-without-options [dir: path]: nothing -> list<path> {
    assert ($dir | str starts-with "/") $"nuon-files-without-options: glob would read ($dir) from the working directory"
    glob ($dir | path join *.nuon) | where not ($it | str ends-with $OPTIONS_SUFFIX) | sort
}

# A dot set value as typed, read as spec's type before any other reading: a string takes the text itself (a quoted one
# unquoted), int and float their digits (a negative too), a bool true or false; any other type nuon, then json. Text
# that is no value of the type comes back unchanged, so the type check names it; an int past 64 bits is refused here.
export def option-value-parse [spec: record, text: any]: nothing -> any {
    let type = $spec.type | str trim --right --char "?"
    if ($text | describe) != "string" { return (if $type == "float" and ($text | describe) == "int" { $text | into float } else { $text }) }
    if ($spec.type | str ends-with "?") and $text == "null" { return null }

    match $type {
        "string" | "path" => {
            let quoted = ($text | str substring 0..0) in $NUON_QUOTES
            # json too: the settings window quotes by JSON.stringify, whose \u0001 nuon does not read
            let unquoted = if $quoted { try { $text | from nuon } catch { try { $text | from json } catch { null } } }
            let value = if ($unquoted | describe) == "string" { $unquoted } else { $text }
            # nushell expands a bare ~/x in dot's argv: a path is stored as ~/x again, since the profile file is shared
            # across machines and logins
            let home = $nu.home-dir
            if $type == "path" and ($value == $home or ($value | str starts-with $"($home)/")) {
                $value | str replace $home "~"
            } else { $value }
        }
        "int" if $text =~ $OPTION_INT_TEXT => {
            try { $text | into int } catch { error make {msg: $"($text) does not fit a 64-bit int"} }
        }
        "float" if $text =~ $OPTION_FLOAT_TEXT => ($text | into float)
        "bool" if $text in ["true" "false"] => ($text == "true")
        "int" | "float" | "bool" => $text
        _ => (try { $text | from nuon } catch { try { $text | from json } catch { $text } })
    }
}

# Whether value fits a spec type; a trailing ? admits null, an int passes as float, a string as path.
def option-type-ok [type: string, value: any]: nothing -> bool {
    let actual = $value | describe
    let wanted = $type | str trim --right --char "?"
    assert (not ($wanted | str ends-with "?")) $"option-type-ok: ($type) takes null twice"
    assert ($wanted != "") "option-type-ok: an option without a type"
    let base = $actual | split row "<" | first

    if $type == "any" or $actual == $wanted or $base == $wanted { return true }
    if ($type | str ends-with "?") and $actual == "nothing" { return true }

    match [$wanted $base] {
        ["float" "int"] | ["path" "string"] => true
        [$w "table"] if ($w == "list" or ($w | str starts-with "list<record") or ($w | str starts-with "table")) => true
        _ => (($wanted | str starts-with "list<") and $actual == "list<any>")
    }
}

def spec-errors [module: record, name: string, spec: record]: nothing -> list<string> {
    # OPTION_TARGET's key, or dot set could not name it
    assert ($name =~ '^[a-z][a-z0-9_]*$') $"spec-errors: ($module.id) has an option '($name)'"
    assert ("type" in $spec) $"spec-errors: ($module.id).($name) has no type"
    let file = $"configs/($module.id)/mod.nu"
    let where = $"($file): option ($name)"
    let cols = $spec | columns
    let unknown = $cols | where $it not-in $SPEC_KEYS | each { $"($where): unknown spec key ($in)" }
    let missing = $SPEC_REQUIRED | where $it not-in $cols | each { $"($where): no ($in)" }

    let enums = [
        (if $spec.apply not-in $OPTION_APPLY { $"($where): apply ($spec.apply) is not one of ($OPTION_APPLY | str join ', ')" })
        (if $spec.scope not-in $OPTION_SCOPE { $"($where): scope ($spec.scope) is not one of ($OPTION_SCOPE | str join ', ')" })
        # dot set applies a live option through the apply verb or the toggle; with neither it changes nothing
        (if $spec.apply == "live" and "apply" not-in $module.native { $"($where): apply live needs an apply verb" })
        (if ($spec.editor? | default "monitors") not-in $OPTION_EDITORS {
            $"($where): editor ($spec.editor) is not one of ($OPTION_EDITORS | str join ', ')"
        })
    ] | compact

    # a label names a choice the settings window shows by it, so one for no choice is a typo
    let unlabelled = $spec.choice_labels? | default {} | columns | where $it not-in ($spec.choices? | default [])
        | each { $"($where): choice_labels names ($in), not one of its choices" }

    let default_bad = if ($missing | is-empty) { option-value-errors $module.id $name $spec $spec.default $file } else { [] }

    $unknown ++ $missing ++ $enums ++ $unlabelled ++ $default_bad
}

# Why value is not valid for spec (type, choices, pattern, min, max), each line naming file and option; empty when fine.
export def option-value-errors [id: string, name: string, spec: record, value: any, file: string]: nothing -> list<string> {
    assert ($file != "") $"option-value-errors: ($id).($name) from no file"
    let bounded = $spec.min? != null and $spec.max? != null
    assert (not $bounded or $spec.min <= $spec.max) $"option-value-errors: ($id).($name) wants ($spec.min?) to ($spec.max?), no value fits"
    let where = $"($file): ($id).($name)"

    if not (option-type-ok $spec.type $value) {
        return [$"($where): ($value | to nuon) is ($value | describe), wants ($spec.type)"]
    }

    # NaN and inf pass every range check, each comparison false; x - x is 0 only for a finite x
    let scalars = if ($value | describe) =~ '^list<(string|int|float)>' { $value } else { [$value] }
    if ($scalars | any {|v| ($v | describe) == "float" and ($v - $v) != 0.0 }) { return [$"($where): ($value | to nuon) is no finite number"] }

    if ($scalars | any {|v| ($v | describe) == "string" and $v =~ $OPTION_TEXT_CONTROL }) {
        # json escapes the character nuon would print as it is
        return [$"($where): ($value | to json --raw) holds a newline or other control character"]
    }

    if ($spec.type | str trim --right --char "?") == "path" and ($value | describe) == "string" and $value =~ $OPTION_PATH_QUOTE {
        return [$"($where): ($value | to json --raw) holds a quote or backslash, which no path may"]
    }

    let choices = $spec.choices? | default []
    # a list option's choices are its entries' (the settings window's multi pick)
    let listed = ($spec.type | str starts-with "list<") and $value != null
    let outside = if $listed { $value } else { [$value] } | where $it != null and $it not-in $choices

    if ($choices | is-not-empty) and ($outside | is-not-empty) {
        return [$"($where): (if $listed { $outside } else { $value } | to nuon) is not one of ($choices | to nuon)"]
    }

    # a string value matches the pattern regex, so a verb parsing it never sees a malformed one
    if ($value | describe) == string and ($spec.pattern? != null) and $value !~ $spec.pattern {
        # the doc says in words what the regex wants
        let wants = if ($spec.doc? | is-empty) { "" } else { $", wanted: ($spec.doc)" }
        return [$"($where): ($value | to nuon) does not match ($spec.pattern)($wants)"]
    }

    let low = if $value != null and ($spec.min? != null) and $value < $spec.min { [$"($where): ($value) is below ($spec.min)"] } else { [] }
    let high = if $value != null and ($spec.max? != null) and $value > $spec.max { [$"($where): ($value) is above ($spec.max)"] } else { [] }

    $low ++ $high
}

# A module's option specs with the implicit enable option and label, group, apply and scope filled in.
export def options-schema [module: record]: nothing -> record {
    assert ($OPTION_ENABLE not-in $module.options) $"options-schema: ($module.id) declares ($OPTION_ENABLE), which is dot's"
    let enable = {
        type: bool
        default: $module.selected
        doc: "Run this module on this machine; the profile can turn off its user layer"
        label: "Enabled"
        apply: relink
        scope: user
    }

    assert (($module.selected | describe) == "bool") $"options-schema: ($module.id) selected is ($module.selected | to nuon)"

    $module.options | insert $OPTION_ENABLE $enable | items {|name, spec|
        let filled = $spec | merge {
            label: ($spec.label? | default ($name | str replace --all "_" " " | str capitalize))
            group: ($spec.group? | default $module.id)
            apply: ($spec.apply? | default $OPTION_APPLY_DEFAULT)
            scope: ($spec.scope? | default $OPTION_SCOPE_DEFAULT)
        }

        [$name $filled]
    } | into record
}

# Lands value on option name with its source, or adds its errors; upsert: a module's update verb shadows nushell's.
def option-land [acc: record, name: string, value: any, source: string, errors: list<string>]: nothing -> record {
    assert ($source in $LAYER_SOURCES) $"option-land: no layer '($source)'"
    if ($errors | is-not-empty) { return ($acc | upsert errors { append $errors }) }
    assert ($name in $acc.values) $"option-land: ($name) is no option, and nothing said so"
    $acc | upsert values { upsert $name $value } | upsert sources { upsert $name $source }
}

# Why a layer may not turn on a module the layer below leaves off: root never reads the profile.
export def enable-raised [id: string, layer: record]: nothing -> string {
    assert ($layer.name in $LAYER_SOURCES) $"enable-raised: no layer '($layer.name)'"
    let fix = if $layer.name == "profile" { "the profile only turns a module off" } else { "add its group to the platform's groups" }
    $"($layer.file): ($id).($OPTION_ENABLE) is true where the machine leaves it off; ($fix)"
}

# What an enable a layer sets over an off below it is worth: nothing. A note, never an error: the machine's off may come
# after it (another machine shares the profile, a group is dropped), and an error would stop the dot set that undoes it.
def enable-overruled [id: string, layer: record]: nothing -> string {
    assert ($layer.name in [platform profile]) $"enable-overruled: dot set stores in no layer '($layer.name)'"
    assert ($id != "") $"enable-overruled: ($layer.file) enables no module"
    let reset = if $layer.name == "profile" { "" } else { "--machine " }
    ($"($layer.file): ($id).($OPTION_ENABLE) is true, but the machine leaves ($id) off and that wins; drop it with: "
        + $"dot set ($reset)--default ($id).($OPTION_ENABLE)")
}

# An option target as its module and key ({mod, key}), null for a target that names no option key.
export def option-target-parse [target: string]: nothing -> any {
    let parsed = $target | parse --regex $OPTION_TARGET | get --optional 0
    assert ($parsed == null or $"($parsed.mod?).($parsed.key?)" == $target) $"option-target-parse: ($target) read as ($parsed | to nuon)"
    $parsed
}

# The spec of m's option key, checked before value is stored in layer ({name, file}); below: the enable under layer.
export def option-store-check [m: record, key: string, value: any, default: bool, below: bool, layer: record]: nothing -> record {
    assert ($layer.name in [platform profile]) $"option-store-check: dot set stores in no layer '($layer.name)'"
    assert ($layer.file != null) $"option-store-check: ($m.id).($key) goes to no file"
    let spec = options-schema $m | get --optional $key
    if $spec == null { error make {msg: $"($m.id) has no option ($key); dot set ($m.id) lists them"} }
    let bad = if $default { [] } else { option-value-errors $m.id $key $spec $value "dot set" }
    if ($bad | is-not-empty) { error make {msg: ($bad | str join "\n")} }
    if $key == $OPTION_ENABLE and $value == true and not $default and not $below { error make {msg: (enable-raised $m.id $layer)} }

    $spec
}

# Stores value at cell in the options file (absent: an empty record), --remove drops it; written only on a change.
export def options-file-set [file: path, cell: list<string>, value: any, --remove]: nothing -> nothing {
    assert ($file | str starts-with "/") $"options-file-set: ($file) depends on the working directory"
    let text = if ($file | path exists) { open --raw $file } else { "{}\n" }
    let updated = $text | options-nuon-set $cell $value --remove=$remove
    assert ($updated | str ends-with "\n") $"options-file-set: ($file) would end without a newline"
    if $updated != $text { $updated | save-atomic $file }
}

# Each module's option values and where each came from, plus every error across the layers and a note per overruled enable.
export def options-resolve [modules: table, platform: record, profile: any, detected: record = {}]: nothing -> record {
    let ids = $modules.id
    assert (($ids | uniq | length) == ($ids | length)) "options-resolve: a module twice"

    let layers = [
        {name: platform, file: ($platform.options_file | default "platform options"), values: $platform.options}
    ] ++ (if $profile == null { [] } else {
        [{name: profile, file: $profile.options_file, values: $profile.options}]
    })

    let unknown_modules = $layers | each {|layer|
        $layer.values | columns | where $it not-in $ids | each {|id| $"($layer.file): ($id) is no module" }
    } | flatten

    let set_ids = $layers | each { $in.values | columns } | flatten | uniq
    let detected_ids = $detected | columns
    assert ($detected_ids | all { $in in $ids }) $"options-resolve: detected values of no module in ($detected_ids | str join ' ')"

    let rows = $modules | par-each --keep-order {|module|
        if ($module.options | is-empty) and $module.id not-in $set_ids and $module.id not-in $detected_ids {
            return {id: $module.id, values: {enable: $module.selected}, sources: {enable: default}, errors: [], notes: []}
        }

        let schema = options-schema $module
        # enable is dot's own, never validated
        let spec_errors = $schema | reject $OPTION_ENABLE | items {|name, spec| spec-errors $module $name $spec } | flatten
        let entries = $detected | get --optional $module.id | default {} | items {|name, value| {name: $name, value: $value} } | where value != null
        # a detected value lands only on an option defaulting to null; one with a default would drop it unseen
        let shadowed = $entries | where {|d| ($schema | get --optional $d.name).default? != null }

        let start = {
            values: ($schema | items {|name, spec| [$name $spec.default?] } | into record)
            sources: ($schema | items {|name, _| [$name default] } | into record)
            errors: ($shadowed | each { $"configs/($module.id)/mod.nu: detect returned ($in.name), whose non-null default always wins" })
            notes: []
        }

        let detected_in = $entries | where name not-in $shadowed.name | reduce --fold $start {|d, acc|
            let spec = $schema | get --optional $d.name

            let bad = if $spec == null { [$"configs/($module.id)/mod.nu: detect returned ($d.name), no option of it"] } else {
                option-value-errors $module.id $d.name $spec $d.value $"configs/($module.id)/mod.nu detect"
            }

            option-land $acc $d.name $d.value detected $bad
        }

        let set = $layers | each {|layer|
            $layer.values | get --optional $module.id | default {} | items {|name, value| {layer: $layer, name: $name, value: $value} }
        }

        let resolved = $set | flatten | reduce --fold $detected_in {|e, acc|
            let spec = $schema | get --optional $e.name

            if $e.name == $OPTION_ENABLE and $e.value == true and not ($acc.values | get $OPTION_ENABLE) {
                return ($acc | upsert notes { append (enable-overruled $module.id $e.layer) })
            }

            let bad = if $spec == null {
                [$"($e.layer.file): ($module.id).($e.name) is no option of it"]
            } else if $e.layer.name == "profile" and $spec.scope == "machine" {
                [$"($e.layer.file): ($module.id).($e.name) is a machine option, set it with dot set --machine"]
            } else { option-value-errors $module.id $e.name $spec $e.value $e.layer.file }

            option-land $acc $e.name $e.value $e.layer.name $bad
        }

        $resolved | select values sources notes | merge {id: $module.id, errors: ($spec_errors ++ $resolved.errors)}
    }

    assert equal ($rows | each { $in.id }) $ids "options-resolve: rows of other modules"
    {
        rows: ($rows | reject errors notes), errors: ($unknown_modules ++ ($rows | get errors | flatten))
        notes: ($rows | get notes | flatten)
    }
}

# Nuon with records and lists one entry per line, never the table form, key order kept; --inline on one line.
export def options-to-nuon [--indent: int = 0, --inline]: any -> string {
    let value = $in
    assert ($indent >= 0) $"options-to-nuon: indent ($indent)"
    let pad = "" | fill --width ($indent * $NUON_INDENT)
    let inner = "" | fill --width (($indent + 1) * $NUON_INDENT)

    match ($value | describe | split row "<" | first) {
        "record" => {
            if ($value | is-empty) { return "{}" }
            if $inline { return $"{($value | items {|k, v| $'(nuon-word $k): ($v | options-to-nuon --inline)' } | str join ', ')}" }
            let lines = $value | items {|k, v| $"($inner)(nuon-word $k): ($v | options-to-nuon --indent ($indent + 1))" }
            $"{\n($lines | str join "\n")\n($pad)}"
        }
        "list" | "table" => {
            if ($value | is-empty) { return "[]" }
            let nested = $value | any {|v| ($v | describe) =~ '^(record|list|table)' }
            if $inline { return $"[($value | each { options-to-nuon --inline } | str join ' ')]" }
            if not $nested { return $"[($value | each { options-to-nuon } | str join ' ')]" }
            let lines = $value | each {|v| $"($inner)($v | options-to-nuon --indent ($indent + 1))" }

            $"[\n($lines | str join "\n")\n($pad)]"
        }
        "string" => (nuon-word $value)
        _ => ($value | to nuon)
    }
}

# A string bare where nuon reads it back as the same string, quoted otherwise.
def nuon-word [text: string]: nothing -> string {
    # true, null, inf and nan would come back as other types
    let bare = $text =~ '^[A-Za-z_][A-Za-z0-9_.-]*$' and (try {
        let back = $"{x: ($text)}" | from nuon | get x
        ($back | describe) == "string" and $back == $text
    } catch { false })

    if $bare { $text } else { $text | to nuon }
}

# text, a nuon record, with cell set (--remove drops it), changing only the entry's lines, else written whole.
export def options-nuon-set [cell: list<string>, value: any, --remove]: string -> string {
    let text = $in
    let record = if ($text | nuon-blank) { {} } else { $text | from nuon | default {} }
    let wanted = $record | nuon-record-set $cell $value $remove
    assert ($cell | is-not-empty) "options-nuon-set: no cell to set"
    assert ($cell | all { $in != "" }) $"options-nuon-set: an empty key in ($cell | to nuon)"
    let chars = $text | split chars
    let spliced = try { nuon-splice $chars (nuon-skip $chars 0) $cell $value $remove | str join } catch { null }

    if $spliced != null and (try { ($spliced | from nuon) == $wanted } catch { false }) { return $spliced }
    if ($text | lines | any { str trim | str starts-with "#" }) {
        error make {msg: $"cannot set ($cell | str join '.') without losing the file's comments: edit it by hand"}
    }

    let whole = $"($wanted | options-to-nuon)\n"
    assert (($whole | from nuon) == $wanted) $"options-nuon-set: the rewritten text reads back as ($whole | from nuon | to nuon)"
    $whole
}

def nuon-record-set [cell: list<string>, value: any, remove: bool]: record -> record {
    let record = $in
    assert ($cell | is-not-empty) "nuon-record-set: no key left"
    let key = $cell.0

    if ($cell | length) == 1 {
        return (if $remove { $record | reject --optional $key } else { $record | upsert $key $value })
    }

    let below = $record | get --optional $key
    # removing under a key that holds no record removes nothing
    if $remove and not ($below | describe | str starts-with record) { return $record }
    let inner = $below | default {} | nuon-record-set ($cell | skip 1) $value $remove
    if ($inner | is-empty) { $record | reject --optional $key } else { $record | upsert $key $inner }
}

# The text of chars from start up to, not including, end.
def nuon-text [chars: list<string>, start: int, end: int]: nothing -> string {
    assert ($start >= 0) $"nuon-text: starts at ($start)"
    assert ($start <= $end) $"nuon-text: ($start) to ($end)"
    assert ($end <= ($chars | length)) $"nuon-text: to ($end) of ($chars | length)"
    $chars | skip $start | first ($end - $start) | str join
}

def nuon-splice [chars: list<string>, open: int, cell: list<string>, value: any, remove: bool]: nothing -> list<string> {
    assert ($cell | is-not-empty) "nuon-splice: no key left"
    if ($chars | get $open) != "{" { error make {msg: "no record"} }
    let scan = nuon-entries $chars $open
    assert ($scan.close > $open) $"nuon-splice: the record at ($open) closes at ($scan.close)"
    let entry = $scan.entries | where key == $cell.0 | get --optional 0
    let span = nuon-text $chars $open ($scan.close + 1)

    if not ($span | str contains "\n") {
        let record = $span | from nuon | nuon-record-set $cell $value $remove
        # the file's own record goes multi-line, a nested one stays on its line
        let root = $open == (nuon-skip $chars 0)
        let text = $record | options-to-nuon --inline=(not $root) --indent ((nuon-indent $chars $open) // $NUON_INDENT)

        return (nuon-replace $chars $open ($scan.close + 1) $text)
    }

    let nested = ($cell | length) > 1
    let through_null = $nested and $entry != null and (nuon-text $chars $entry.value_start $entry.value_end) == "null"

    if $through_null and $remove { return $chars }

    if $nested and $entry != null and not $through_null {
        if ($chars | get $entry.value_start) != "{" { error make {msg: "no record"} }
        let inner = nuon-splice $chars $entry.value_start ($cell | skip 1) $value $remove
        let left = nuon-entries $inner $open | get entries | where key == $cell.0 | first
        let empty = nuon-text $inner $left.value_start $left.value_end | from nuon | is-empty

        return (if $empty { nuon-entry-remove $inner $left } else { $inner })
    }

    if $remove { return (if $entry == null { $chars } else { nuon-entry-remove $chars $entry }) }
    let landed = if $nested { {} | nuon-record-set ($cell | skip 1) $value false } else { $value }

    if $entry == null {
        let line = nuon-line-start $chars $scan.close
        let indent = nuon-indent $chars $scan.close

        if ($line + $indent) != $scan.close { error make {msg: "closing brace after an entry"} }
        let pad = "" | fill --width ($indent + $NUON_INDENT)
        let text = $"($pad)(nuon-word $cell.0): ($landed | options-to-nuon --indent ($indent // $NUON_INDENT + 1))\n"

        return (nuon-replace $chars $line $line $text)
    }

    let text = $landed | options-to-nuon --indent ((nuon-indent $chars $entry.key_start) // $NUON_INDENT)
    nuon-replace $chars $entry.value_start $entry.value_end $text
}

def nuon-replace [chars: list<string>, start: int, end: int, text: string]: nothing -> list<string> {
    assert ($start <= $end) $"nuon-replace: ($start) to ($end)"
    assert ($end <= ($chars | length)) $"nuon-replace: to ($end) of ($chars | length)"
    ($chars | first $start) ++ ($text | split chars) ++ ($chars | skip $end)
}

# An entry alone on its lines, with its trailing comma or comment; any other is left to the whole rewrite.
def nuon-entry-remove [chars: list<string>, entry: record]: nothing -> list<string> {
    assert ($entry.value_end > $entry.key_start) $"nuon-entry-remove: ($entry.key) from ($entry.key_start) to ($entry.value_end)"
    let start = nuon-line-start $chars $entry.key_start
    if ($start + (nuon-indent $chars $entry.key_start)) != $entry.key_start { error make {msg: "entry shares its line"} }
    let rest = $chars | skip $entry.value_end | take while { $in != "\n" } | str join
    if not ($rest =~ '^[ \t]*,?[ \t]*(#.*)?$') { error make {msg: "entry shares its line"} }
    nuon-replace $chars $start ($entry.value_end + ($rest | str length) + 1) ""
}

def nuon-line-start [chars: list<string>, at: int]: nothing -> int {
    assert ($at >= 0) $"nuon-line-start: at ($at)"
    assert ($at <= ($chars | length)) $"nuon-line-start: at ($at) of ($chars | length)"
    let start = $at - ($chars | first $at | reverse | take while { $in != "\n" } | length)
    assert ($start == 0 or ($chars | get ($start - 1)) == "\n") $"nuon-line-start: ($start) begins no line"
    $start
}

def nuon-indent [chars: list<string>, at: int]: nothing -> int {
    $chars | skip (nuon-line-start $chars $at) | take while { $in == " " } | length
}

# The index of the next char that is no blank, comma or comment.
def nuon-skip [chars: list<string>, from: int]: nothing -> int {
    let count = $chars | length
    assert ($from >= 0) $"nuon-skip: from ($from)"
    assert ($from <= $count) $"nuon-skip: from ($from) of ($count)"
    mut at = $from

    while $at < $count {
        let c = $chars | get $at
        if $c == "#" {
            while $at < $count and ($chars | get $at) != "\n" { $at += 1 }
        } else if $c =~ '^[\s,]$' { $at += 1 } else { break }
    }

    $at
}

def nuon-string-end [chars: list<string>, open: int]: nothing -> int {
    let quote = $chars | get $open
    let count = $chars | length
    assert ($quote in $NUON_QUOTES) $"nuon-string-end: ($quote) opens no string"
    mut at = $open + 1
    mut end = -1

    while $end < 0 and $at < $count {
        let c = $chars | get $at
        if $quote == '"' and $c == "\\" { $at += 2 } else if $c == $quote { $end = $at + 1 } else { $at += 1 }
    }

    if $end < 0 { error make {msg: "unterminated string"} }

    assert ($end <= $count) $"nuon-string-end: ends at ($end) of ($count)"
    $end
}

# The index after the value starting at from: a string, a record or list with its nested ones, or a bare word.
def nuon-value-end [chars: list<string>, from: int]: nothing -> int {
    let count = $chars | length
    assert ($from < $count) $"nuon-value-end: no value at ($from) of ($count)"
    let first = $chars | get $from

    if $first in $NUON_QUOTES { return (nuon-string-end $chars $from) }
    mut at = $from

    if $first not-in $NUON_OPEN {
        while $at < $count and not (($chars | get $at) =~ '^[\s,\]}]$') { $at += 1 }
        return $at
    }

    mut depth = 0
    mut end = -1

    while $end < 0 and $at < $count {
        let c = $chars | get $at

        if $c in $NUON_QUOTES {
            $at = nuon-string-end $chars $at
        } else if $c == "#" and ($chars | get ($at - 1)) =~ '^[\s,\[{]$' {
            while $at < $count and ($chars | get $at) != "\n" { $at += 1 }
        } else {
            if $c in $NUON_OPEN { $depth += 1 }
            if $c in $NUON_CLOSE { $depth -= 1 }
            $at += 1
            if $depth == 0 { $end = $at }
        }
    }

    if $end < 0 { error make {msg: "unclosed record or list"} }

    assert ($end > $from) $"nuon-value-end: the value at ($from) ends at ($end)"
    $end
}

# The record opening at open: each entry's key and where key and value start and end, and its closing brace.
def nuon-entries [chars: list<string>, open: int]: nothing -> record {
    assert (($chars | get $open) == "{") $"nuon-entries: no record opens at ($open)"
    mut at = $open + 1
    mut entries = []

    $at = nuon-skip $chars $at

    while ($chars | get $at) != "}" {
        let key_start = $at

        let key_end = if ($chars | get $at) in $NUON_QUOTES { nuon-string-end $chars $at } else {
            $at + ($chars | skip $at | take while { $in != ":" and not ($in =~ '^\s$') } | length)
        }

        assert ($key_end > $key_start) $"nuon-entries: an empty key at ($key_start)"
        let word = nuon-text $chars $key_start $key_end
        let key = if ($word | str substring 0..0) in $NUON_QUOTES { $word | from nuon } else { $word }

        $at = $key_end + ($chars | skip $key_end | take while { $in =~ '^[ \t]$' } | length)
        if ($chars | get $at) != ":" { error make {msg: $"no colon after ($word)"} }
        let value_start = nuon-skip $chars ($at + 1)
        let value_end = nuon-value-end $chars $value_start
        assert ($value_end > $value_start) $"nuon-entries: an empty value at ($value_start)"

        $entries = $entries | append {key: $key, key_start: $key_start, value_start: $value_start, value_end: $value_end}
        $at = nuon-skip $chars $value_end
    }

    {entries: $entries, close: $at}
}
