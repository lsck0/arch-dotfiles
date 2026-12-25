#!/usr/bin/env -S nu --no-config-file
# Offline on a copy of config/: tier A without plugins, tier B with them bound read-only (skipped off their pins).

use std/assert
use checks.nu [check checks-exit sandbox-dirs env-args]

const HERE = path self .
const REPO = path self ../../..
const LIB = path self ../../../scripts/lib
const THEMES = path self ../../../themes
const THEME_LUA = path self config/lua/theme.lua
const LAZY_LOCK = path self config/lazy-lock.json
const HOOK_LUA = path self test/hook.lua
const PYTHON_LUA = path self test/python.lua
const SESSION_LUA = path self test/session.lua
const EVAL_WAIT_MAX = 20sec
# a start without plugins takes well under a second; the key wait it guards against never returns
const CLONE_FAIL_WAIT_MAX = 5sec
# only a hang guard: the session and the servers it starts take 2 s alone, and over 30 s beside the whole lint
const SESSION_WAIT_MAX = 2min
const DRAIN_WAIT_MS = 5000
const PUSH_WAIT_MS = 10000
const TEST_TIME_MAX = 10sec
const FALLBACK_SCHEME = "wal"
# not the default (ayu-dark), so the marker is seen read; the push theme differs from the last theme applied
const MARKER_THEME = "nord"
const PUSH_THEME = "dracula"
const CLONE_FAILED = "Failed to clone lazy.nvim"

# tex is vimtex's own syntax, every other one treesitter's
const FIXTURES = [
    [name body highlight];
    ["init.lua" "local x = 1\nreturn x\n" true]
    ["main.py" "def main():\n    return 1\n" true]
    ["notes.md" "# notes\n\ntext\n" true]
    ["paper.tex" "\\documentclass{article}\n\\begin{document}\ntext\n\\end{document}\n" false]
    ["script.nu" "def main [] { 1 }\n" true]
    ["run.sh" "#!/bin/sh\necho 1\n" true]
]

# No terminal so a cond reading one (image.nvim) sees the same everywhere; a copy, as lazy and zg write back.
def sandbox-create [root: path]: nothing -> record {
    let env_dirs = sandbox-dirs $root
    let config = $env_dirs.XDG_CONFIG_HOME | path join nvim
    assert not ($config | path exists) $"sandbox-create: ($root) holds a sandbox already"
    ^cp --recursive ($HERE | path join config) $config
    assert equal (open --raw ($config | path join init.lua)) (open --raw ($HERE | path join config init.lua)) "sandbox-create: config/ was not copied"

    $env_dirs | insert PATH ($env.PATH | str join ":") | insert LANG C.UTF-8 | insert DOTFILES $REPO
}

def offline [sandbox: record, command: list<string>]: nothing -> record {
    assert ($sandbox.HOME != $nu.home-dir) "offline: this sandbox is the real home"
    assert (which $command.0 | is-not-empty) $"offline: no ($command.0) on PATH"
    ^env -i ...($sandbox | env-args) unshare --user --map-current-user --net ...$command | complete
}

# a1, a2, a3: the link eval, the plan-time probe and a plain start, on a fresh install off the network
def fresh-install [root: path]: nothing -> list<record> {
    let sandbox = sandbox-create $root
    assert not ($sandbox.XDG_DATA_HOME | path join nvim | path exists) "fresh-install: the sandbox has nvim data already"
    let call = $"cd ($HERE | to nuon); use ($HERE | to nuon); nvim link {spell_languages: [en], deps: {}} | compact | where kind == step | to nuon"
    let start = date now
    let link = offline $sandbox [timeout $"($EVAL_WAIT_MAX / 1sec)" nu --no-config-file -I $LIB -c $call]
    let link_took = (date now) - $start
    let prefetch = if $link.exit_code == 0 { $link.stdout | from nuon | where target == prefetch | get --optional 0 }
    let probe = offline $sandbox [nvim --headless --cmd "lua vim.g.dot_probe = true" -c qa]
    let data = $sandbox.XDG_DATA_HOME
    let bootstrapped = {lazy: ($data | path join nvim lazy | path exists), git: (glob $"($data)/**/.git" | length)}
    let clone_start = date now
    let clone = offline $sandbox [timeout $"($CLONE_FAIL_WAIT_MAX / 1sec)" nvim --headless]
    let clone_took = (date now) - $clone_start

    [
        (check "link: evaluates" {exit: 0, stderr: ""} {exit: $link.exit_code, stderr: ($link.stderr | str trim)})
        (check $"link: within ($EVAL_WAIT_MAX)" true ($link_took <= $EVAL_WAIT_MAX))
        (check "link: declares prefetch with --network" true ($prefetch.network? == true))
        (check "probe: quiet" {exit: 0, stderr: ""} {exit: $probe.exit_code, stderr: ($probe.stderr | str trim)})
        (check "probe: never bootstraps lazy" {lazy: false, git: 0} $bootstrapped)
        (check $"clone failure: exits 1 within ($CLONE_FAIL_WAIT_MAX)" 1 $clone.exit_code)
        (check $"clone failure: says ($CLONE_FAILED)" true ($clone.stderr | str contains $CLONE_FAILED))
        (check $"clone failure: took ($clone_took)" true ($clone_took < $CLONE_FAIL_WAIT_MAX))
    ]
}

def python-stub [dir: path]: nothing -> path {
    assert not ($dir | path join bin python | path exists) $"python-stub: ($dir) has its python already"
    mkdir ($dir | path join bin)
    let python = $dir | path join bin python
    "#!/bin/sh\n" | save $python
    ^chmod +x $python
    assert equal (^$python | complete).exit_code 0 $"python-stub: ($python) does not run"

    $python
}

def script-save [file: path, body: string]: nothing -> nothing {
    assert ($body != "") $"script-save: ($file) would do nothing"
    assert not ($file | path exists) $"script-save: ($file) is there already"
    mkdir ($file | path dirname)
    $"#!/bin/sh\n($body)\n" | save $file
    ^chmod +x $file
}

# lib/python.lua's order: a set root, then $VIRTUAL_ENV's python, root/.venv's, the poetry env of a pyproject, nothing.
def python-model [case: record]: nothing -> any {
    assert ($case.root.dotvenv == null or ($case.root.dotvenv | path exists)) $"($case.case): .venv's python was never made"
    assert ($case.venv.python == null or ($case.venv.python | path exists)) $"($case.case): the active venv's python was never made"
    if $case.root.path == null or $case.root.path == "" { return null }
    if $case.venv.python != null { return $case.venv.python }
    if $case.root.dotvenv != null { return $case.root.dotvenv }
    if $case.root.pyproject and $case.poetry.env != null { return $case.poetry.env }

    null
}

# a4: every root kind, $VIRTUAL_ENV and poetry state in one nvim, each answer against the model
def python-cases [root: path]: nothing -> list<record> {
    let sandbox = sandbox-create $root
    let tools = $root | path join tools

    mkdir $tools
    ^ln -s (which timeout | get 0.path) ($tools | path join timeout)
    let poetry_env = $root | path join poetry-env bin python
    script-save ($root | path join poetry-ok poetry) $"echo ($poetry_env)"
    script-save ($root | path join poetry-fail poetry) "exit 1"

    let projects = [[dotvenv pyproject]; [false false] [false true] [true false] [true true]] | each {|p|
        let dir = $root | path join $"project-($p.dotvenv)-($p.pyproject)"
        mkdir $dir
        if $p.pyproject { "" | save ($dir | path join pyproject.toml) }
        {name: ($dir | path basename), path: $dir, pyproject: $p.pyproject, dotvenv: (if $p.dotvenv { python-stub ($dir | path join .venv) })}
    }

    let roots = [
        {name: null, path: null, pyproject: false, dotvenv: null}
        {name: empty, path: "", pyproject: false, dotvenv: null}
        {name: missing, path: ($root | path join missing), pyproject: false, dotvenv: null}
        ...$projects
    ]

    let venvs = [
        {name: unset, path: null, python: null}
        {name: active, path: ($root | path join active), python: (python-stub ($root | path join active))}
        {name: bare, path: ($root | path join bare), python: null}
    ]

    mkdir ($root | path join bare)

    let poetries = [
        {name: absent, path: [$tools], env: null}
        {name: ok, path: [($root | path join poetry-ok) $tools], env: $poetry_env}
        {name: fails, path: [($root | path join poetry-fail) $tools], env: null}
    ]

    let cases = $roots | each {|r| $venvs | each {|v| $poetries | each {|p| {root: $r, venv: $v, poetry: $p} } } } | flatten | flatten
    | each { insert case $"python root=($in.root.name) VIRTUAL_ENV=($in.venv.name) poetry=($in.poetry.name)" }

    assert equal ($cases | get case | uniq | length) ($cases | length) "python-cases: two cases share a name"
    # each drops the null of a case without a python
    let pythons = $cases | each { python-model $in }
    assert (($pythons | length) < ($cases | length)) "python-cases: no case is without a python"
    assert ($poetry_env in $pythons) "python-cases: no case reaches poetry's python"

    let input = $root | path join cases.json
    $cases | each {|c| {case: $c.case, root: $c.root.path, virtual_env: $c.venv.path, path: ($c.poetry.path | str join ":")} } | to json | save $input

    let run = ^env -i ...($sandbox | env-args) nvim --clean --headless -l $PYTHON_LUA ($HERE | path join config lua) $input | complete
    let answers = $run.stdout | lines | each { from json } | reduce --fold {} {|a, acc| $acc | insert $a.case $a.got }
    assert equal ($answers | columns | where $it not-in $cases.case) [] "python-cases: nvim answered a case nobody asked"
    let run_row = check "python: nvim runs every case" {exit: 0, stderr: ""} {exit: $run.exit_code, stderr: ($run.stderr | str trim)}

    $cases | each {|c| check $c.case (python-model $c) ($answers | get --optional $c.case) } | prepend $run_row
}

# theme.lua's COLORSCHEMES as {name: scheme}
def colorschemes []: nothing -> record {
    let bodies = open --raw $THEME_LUA | parse --regex '(?s)local COLORSCHEMES = \{(?<body>.*?)\n\}' | get body
    assert equal ($bodies | length) 1 "colorschemes: theme.lua has not one COLORSCHEMES table"
    let rows = $bodies.0 | parse --regex '\["(?<name>[^"]+)"\] = "(?<scheme>[^"]+)"'
    assert equal ($rows | length) ($bodies.0 | lines | where $it =~ '^\s*\[' | length) "colorschemes: an entry of theme.lua does not parse"
    assert equal ($rows.name | uniq --repeated) [] "colorschemes: theme.lua maps a theme twice"
    $rows | reduce --fold {} {|r, acc| $acc | insert $r.name $r.scheme }
}

def theme-names []: nothing -> list<string> {
    let names = glob ($THEMES | path join "*.json") | each { path parse | get stem } | sort
    assert ($names | is-not-empty) $"theme-names: no theme in ($THEMES)"
    for used in [$MARKER_THEME $PUSH_THEME] { assert ($used in $names) $"theme-names: the test's ($used) is gone from ($THEMES)" }
    $names
}

# a5, only when tier B skips: every theme still has its entry
def themes-mapped []: nothing -> list<record> {
    let mapped = colorschemes | columns
    assert ($FALLBACK_SCHEME not-in $mapped) $"themes-mapped: ($FALLBACK_SCHEME) stands for a theme without an entry"
    [(check "every theme has a COLORSCHEMES entry" [] (theme-names | where $it not-in $mapped))]
}

def plugins-data []: nothing -> path {
    let data = $env.XDG_DATA_HOME? | default ($env.HOME | path join .local share)
    assert ($data | str starts-with "/") $"plugins-data: XDG_DATA_HOME is ($data), bwrap needs an absolute path"
    $data | path join nvim
}

# The installed plugins under throwaway overlays (lua_ls's log, vim.pack's site dir write there, the host copy never
# changes), at the sandbox's data dir and at their own path, where mason's absolute bin links point; all else read-only
# but the sandbox, offline, in its own pid namespace.
def bound [sandbox: record, root: path, command: list<string>]: nothing -> record {
    let data = $sandbox.XDG_DATA_HOME | path join nvim
    mkdir $data
    assert ($data != (plugins-data)) "bound: the sandbox's data dir is the real one"
    assert ($data | str starts-with $"($root)/") $"bound: ($data) lies outside ($root), the one writable bind"

    (^env -i ...($sandbox | env-args) bwrap --ro-bind / / --dev /dev --proc /proc --bind $root $root
        --overlay-src (plugins-data) --tmp-overlay $data --overlay-src (plugins-data) --tmp-overlay (plugins-data)
        --unshare-net --unshare-pid --die-with-parent --chdir $HERE ...$command) | complete
}

# The wal cache and style.json for the marker theme, then the plugins off their pins.
const PREPARE_NU = '
use mod.nu [plugins-stale theme]
use ../../core/wallust/scripts/palette.nu [style-json]
theme {} "" | where kind == file | each {|f| mkdir ($f.target | path dirname); $f.content | save --force $f.target } | ignore
mkdir ($env.XDG_CONFIG_HOME | path join dotfiles)
style-json | save ($env.XDG_CONFIG_HOME | path join dotfiles style.json)
plugins-stale | to nuon
'

def plugins-skip [reason: string]: nothing -> list<record> {
    assert ($reason != "") "plugins-skip: a skip names its reason"
    print --stderr $"nvim.test: warn: skipped the plugin tier, ($reason)"
    themes-mapped
}

# b1 to b4 in one started nvim (test/session.lua)
def plugins-start [root: path]: nothing -> list<record> {
    if (which bwrap | is-empty) { return (plugins-skip "needs bwrap") }
    if not (plugins-data | path join lazy lazy.nvim .git | path exists) { return (plugins-skip "no plugins installed") }
    let sandbox = sandbox-create $root
    let marker = $sandbox.XDG_CACHE_HOME | path join wal nvim_theme
    mkdir ($marker | path dirname)
    $MARKER_THEME | save $marker
    ^cp ($THEMES | path join $"($MARKER_THEME).json") ($marker | path dirname | path join colors.json)
    let prepare = bound $sandbox $root [nu --no-config-file -I $LIB -c $PREPARE_NU]

    if $prepare.exit_code != 0 {
        return (themes-mapped | prepend (check "theme verb and plugins-stale run" "" ($prepare.stderr | str trim)))
    }

    let stale = $prepare.stdout | from nuon

    if ($stale | is-not-empty) {
        return (plugins-skip $"plugins off their lazy-lock.json pins \(dot apply programming/nvim\): ($stale | str join ' ')")
    }

    let project = $sandbox.HOME | path join project
    mkdir $project

    let fixtures = $FIXTURES | each {|f|
        let file = $project | path join $f.name
        $f.body | save $file
        {path: $file, highlight: $f.highlight}
    }

    assert ($fixtures.highlight | any { not $in }) "plugins-start: no fixture without a treesitter highlight"
    assert equal ($fixtures.path | uniq --repeated) [] "plugins-start: two fixtures share a file"
    let schemes = colorschemes
    let results = $root | path join results.json
    assert (($schemes | get $MARKER_THEME) != ($schemes | get $PUSH_THEME)) "plugins-start: the push would change nothing"
    assert ((theme-names | last) != $PUSH_THEME) "plugins-start: the push theme is the last one applied"
    let input = $root | path join input.json

    {
        drain_ms: $DRAIN_WAIT_MS
        fixtures: $fixtures
        marker_scheme: ($schemes | get $MARKER_THEME)
        wal_colors: ($marker | path dirname | path join colors.json)
        themes: (theme-names | each {|t|
            let scheme = $schemes | get --optional $t | default $FALLBACK_SCHEME
            {name: $t, scheme: $scheme, colors: ($THEMES | path join $"($t).json")}
        })
        push: {
            theme: $PUSH_THEME
            scheme: ($schemes | get $PUSH_THEME)
            marker: $marker
            cwd: $HERE
            command: [nu --no-config-file -I $LIB -c "use mod.nu [theme-push]; theme-push"]
            wait_ms: $PUSH_WAIT_MS
        }
        results: $results
    } | to json | save $input

    let session = [nvim --headless --cmd $"luafile ($HOOK_LUA)" -c $"luafile ($SESSION_LUA)"]
    let run = bound ($sandbox | insert DOT_TEST_INPUT $input) $root [timeout $"($SESSION_WAIT_MAX / 1sec)" ...$session]
    let rows = if ($results | path exists) { open $results } else { [] }
    let foreign = $rows | where {|row| $row.case? == null }
    assert ($foreign | is-empty) $"plugins-start: session.lua wrote rows without a case: ($foreign | to nuon)"

    [
        (check "session: exits quietly" {exit: 0, stderr: ""} {exit: $run.exit_code, stderr: ($run.stderr | str trim)})
        (check "session: reports" true ($rows | is-not-empty))
    ] ++ ($rows | each { select case ok want got })
}

def main [] {
    if (which nvim unshare | length) < 2 { print --stderr "nvim.test: warn: skipped, needs nvim and unshare"; return }

    if (do { ^unshare --user --map-current-user --net true } | complete).exit_code != 0 {
        print --stderr "nvim.test: warn: skipped, no user namespaces"
        return
    }

    let lock = open --raw $LAZY_LOCK | hash sha256
    let root = mktemp --directory --tmpdir dot-nvim-test-XXXXXX
    let start = date now

    let rows = try {
        [{|| fresh-install ($root | path join fresh) } {|| python-cases ($root | path join python) } {|| plugins-start ($root | path join plugins) }]
        | par-each {|tier| do $tier } | flatten
    } catch {|e|
        rm --recursive --force $root
        error make {msg: $"nvim.test: ($e.rendered)"}
    }

    let took = (date now) - $start
    rm --recursive --force $root

    let lock_row = check "lazy-lock.json unchanged" $lock (open --raw $LAZY_LOCK | hash sha256)
    checks-exit nvim.test ($rows | append $lock_row) --took $took --budget $TEST_TIME_MAX
}
