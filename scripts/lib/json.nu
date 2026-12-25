# JSON edits as data, for json-merge: json-set and json-delete records applied in order by json-edits-apply.

use std/assert

export def json-set [path: list<string>, value: any]: nothing -> record {
    assert ($path | is-not-empty) "json-set: an empty path would replace the document"
    assert ("" not-in $path) $"json-set: a blank key in ($path | to nuon)"
    {path: $path, value: $value}
}

export def json-delete [path: list<string>]: nothing -> record {
    assert ($path | is-not-empty) "json-delete: an empty path would delete the document"
    assert ("" not-in $path) $"json-delete: a blank key in ($path | to nuon)"
    {path: $path, delete: true}
}

export def json-edits-apply [edits: list<record>]: any -> any {
    let start = $in
    assert ($start != null) "json-edits-apply: no document"

    let edited = $edits | reduce --fold $start {|edit, doc|
        if ($edit.path | is-empty) { error make {msg: "json edit with an empty path"} }
        assert (($edit.delete? | default false) or "value" in $edit) $"json edit of ($edit.path | str join '.') neither sets nor deletes"
        let cell = $edit.path | into cell-path
        if ($edit.delete? | default false) { $doc | reject --optional $cell } else { $doc | upsert $cell $edit.value }
    }

    if ($edits | is-empty) { return $edited }
    let last = $edits | last
    let wanted = if ($last.delete? | default false) { {absent: true} } else { {value: $last.value} }
    assert ((json-slot $edited $last.path) == $wanted) $"json-edits-apply: ($last.path | str join '.') did not take its edit"
    $edited
}

# What a path holds: {value: v}, or {absent: true} when the document has no such key.
def json-slot [doc: any, path: list<string>]: nothing -> record {
    assert ($path | is-not-empty) "json-slot: an empty path names no key"
    let parent = if ($path | length) == 1 { $doc } else { $doc | get --optional ($path | drop | into cell-path) }
    if ($parent | describe) !~ '^record' or ($path | last) not-in ($parent | columns) { return {absent: true} }
    {value: ($parent | get ($path | last))}
}

# Each edited path with what it held before dot first set it and what dot sets; known keys keep their before-values.
export def json-keys [current: any, edits: list<record>, known: list<record>]: nothing -> list<record> {
    assert (($known | get --optional path | uniq | length) == ($known | length)) "json-keys: a path recorded twice has two before-values"
    $edits | each {|e|
        let kept = $known | where path == $e.path | get --optional 0
        let before = if $kept != null { $kept.before } else { json-slot $current $e.path }
        {path: $e.path, before: $before, set: (if ($e.delete? | default false) { {absent: true} } else { {value: $e.value} })}
    }
}

# Puts back what each key held before dot set it, only where it still holds dot's value: a hand edit since stays.
export def json-keys-restore [keys: list<record>]: any -> any {
    let start = $in
    assert ($start != null) "json-keys-restore: no document"
    assert ($keys | all { $in.path | is-not-empty }) "json-keys-restore: an empty path would replace the document"

    $keys | reduce --fold $start {|k, doc|
        if ($k.before.unknown? | default false) or (json-slot $doc $k.path) != $k.set { return $doc }
        let cell = $k.path | into cell-path
        if ($k.before.absent? | default false) { $doc | reject --optional $cell } else { $doc | upsert $cell $k.before.value }
    }
}
