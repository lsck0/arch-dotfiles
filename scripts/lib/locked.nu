# Writes that must not interleave, run under flock by state-locked with json args on stdin.

use json.nu [json-edits-apply json-keys json-keys-restore]
use ini.nu [ini-apply]
use state.nu [save-atomic]
use std/assert

def main [] {
    error make {msg: "locked.nu <json-update|ini-update>"}
}

# Restores dropped keys, applies the edits, prints {changed, owned, keys}: owned when the file had the recorded sum.
def "main json-update" []: string -> nothing {
    let args = $in | from json
    assert ($args.file | str starts-with "/") $"json-update: ($args.file) depends on the working directory"
    let raw = if ($args.file | path exists) { open --raw $args.file } else { "" }
    let current = if ($raw | str trim | is-empty) { {} } else { $raw | from json }
    let keys = json-keys $current $args.edits $args.known
    assert (($keys | length) == ($args.edits | length)) $"json-update ($args.file): ($keys | length) keys recorded for ($args.edits | length) edits"
    let merged = $current | json-keys-restore ($args.drop? | default []) | json-edits-apply $args.edits

    if $merged == $current and ($raw | str trim | is-not-empty) {
        print ({changed: false, owned: false, keys: $keys} | to json --raw)
        return
    }

    let owned = ($raw | is-not-empty) and ($raw | hash sha256) == $args.recorded_sum
    # a new file may hold tokens (mcp specs): private from its first byte
    let mode = if not ($args.file | path exists) { "600" }
    $merged | to json --indent 2 | $"($in)\n" | save-atomic $args.file --mode $mode
    print ({changed: true, owned: $owned, keys: $keys} | to json --raw)
}

# Follows a link (save writes through it), so the file it points to keeps every key the module does not set.
def "main ini-update" []: string -> nothing {
    let args = $in | from json
    assert ($args.file | str starts-with "/") $"ini-update: ($args.file) depends on the working directory"
    assert ($args.edits | all {|e| ($e.values | is-not-empty) }) $"ini-update ($args.file): an edit without values"
    let raw = if ($args.file | path exists) { open --raw $args.file } else { "" }
    let merged = $args.edits | reduce --fold $raw {|e, text| $text | ini-apply $e.values $e.missing_only }

    if $merged == $raw { return }
    assert ($merged != "") $"ini-update ($args.file): the edits emptied it"
    $merged | save-atomic $args.file
    print changed
}

