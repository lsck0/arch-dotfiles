# What every *.test.nu shares: check rows, the failure exit, a sandbox's dirs and env, fake executables.

use std/assert

const SANDBOX_DIRS = {
    HOME: home, XDG_CONFIG_HOME: config, XDG_DATA_HOME: data, XDG_STATE_HOME: state, XDG_CACHE_HOME: cache
    XDG_RUNTIME_DIR: runtime, TMPDIR: tmp
}

export def check [case: string, want: any, got: any]: nothing -> record {
    assert ($case != "") "check: a row without a name says nothing when it fails"
    {case: $case, ok: ($want == $got), want: $want, got: $got}
}

# Prints every failed row and exits 1 when one failed; a took past budget only warns.
export def checks-exit [name: string, rows: list<record>, --took: duration, --budget: duration]: nothing -> nothing {
    assert ($rows | is-not-empty) $"checks-exit ($name): no check ran"
    assert ($budget == null or $took != null) $"checks-exit ($name): a budget of ($budget) and no time to hold against it"
    let failed = $rows | where not ok
    # a loaded machine (lint runs every test at once) is no defect in the config
    if $budget != null and $took > $budget { print --stderr $"($name): warn: took ($took), over its ($budget) budget" }
    if ($failed | is-empty) { return }
    $failed | each { print --stderr $"($in.case): want ($in.want | to nuon), got ($in.got | to nuon)" }
    print --stderr $"($name): ($failed | length) of ($rows | length) checks failed"
    exit 1
}

# HOME, the XDG dirs and TMPDIR under root, made, the runtime dir private.
export def sandbox-dirs [root: path]: nothing -> record {
    assert ($root | str starts-with "/") $"sandbox-dirs: ($root) depends on the working directory"
    let dirs = $SANDBOX_DIRS | items {|name, dir| {$name: ($root | path join $dir)} } | into record
    assert ($nu.home-dir not-in ($dirs | values)) $"sandbox-dirs: ($root) holds the real home"

    $dirs | values | each { mkdir $in }
    ^chmod 700 $dirs.XDG_RUNTIME_DIR
    assert ($dirs | values | all { path exists }) $"sandbox-dirs: a dir is missing under ($root)"
    $dirs
}

# A record as `env -i` arguments.
export def env-args []: record -> list<string> {
    let variables = $in
    assert ($variables | columns | all { $in !~ '=|^-|^$' }) $"env-args: env would misread a name of ($variables | columns | str join ' ')"
    $variables | items {|name, value| $"($name)=($value)" }
}

# Each stub, name to text, as an executable in bin; with shebang the text is its body.
export def stubs-save [bin: path, stubs: record, --shebang: string]: nothing -> nothing {
    assert ($stubs | columns | all { $in !~ '/' }) $"stubs-save: a path among ($stubs | columns | str join ' ')"
    assert ($shebang == null or ($shebang | str starts-with "#!/")) $"stubs-save: ($shebang) is no shebang"
    mkdir $bin

    $stubs | items {|name, text|
        let file = $bin | path join $name
        if $shebang == null { $text } else { $"($shebang)\n($text)\n" } | save --force $file
        ^chmod 755 $file
    } | ignore
    assert ($stubs | columns | all {|name| $bin | path join $name | path exists }) $"stubs-save: a stub is missing in ($bin)"
}
