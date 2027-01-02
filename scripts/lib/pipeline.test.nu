#!/usr/bin/env -S nu --no-config-file
# Pure records in, reasons and pending lines out; the scheduler, bounds, locks and network are in sim.test.nu.
use pipeline.nu [
    packages-gate packages-absent links-alive module-held pending-lines pending-network pending-user-only
    secrets-stamp lib-stamp imports-closed imports-outside barriers-run input-converged eval-plan target-clashes pipeline-apply
    module-readers
]
use modules.nu [modules-eval imports-map]
use converge.nu [plan-module]
use module.nu [exec]
use online.nu [DNS_TLS_PENDING remote-pending]
use std/assert
use checks.nu [stubs-save]

const MISSING_HINT = "dot apply --packages"
# any commit id: the gitlink an enclosing repo records for a submodule checkout
const SUBMODULE_COMMIT = "0123456789abcdef0123456789abcdef01234567"
const TIMEOUT_JOBS = 4
const TIMEOUT_BOUND = 2sec
# far under the hung module's 30 s, far over what killing it costs on a loaded machine
const TIMEOUT_TOOK_MAX = 15sec

def gate-cases []: nothing -> nothing {
    let declared = [
        [id pacman flatpak nix];
        [a/none [] [] []]
        [a/installed [bash] [] []]
        [a/pacman [bash sbctl] [] []]
        [a/flatpak [] [org.example.App] []]
        [a/nix [bash] [] [devenv]]
    ]

    let absent = {pacman: [sbctl], flatpak: [org.example.App], nix: [devenv]}
    let gate = packages-gate $declared $absent

    let cases = [
        [id wants];
        [a/none null]
        [a/installed null]
        [a/pacman $"packages missing: sbctl; ($MISSING_HINT)"]
        [a/flatpak $"packages missing: org.example.App; ($MISSING_HINT)"]
        [a/nix $"packages missing: devenv; ($MISSING_HINT)"]
    ]

    for c in $cases {
        let got = $gate | get --optional $c.id
        assert equal $got $c.wants $"gate ($c.id): got ($got | to nuon), wants ($c.wants | to nuon)"
    }

    assert equal (packages-gate $declared {pacman: [], flatpak: [], nix: []}) {} "gate: nothing absent still holds a module"
}

# nftables opens the port base/ssh.port names, so root's set of it runs both.
def readers-cases []: nothing -> nothing {
    let modules = [
        [id verbs cfg meta];
        [base/ssh [system] {enable: true} {deps: []}]
        [base/nftables [system] {enable: true} {deps: [], reads: [base/ssh]}]
        [base/fail2ban [link system] {enable: true} {deps: [base/ssh]}]
        [desktop/bar [link] {enable: true} {deps: [base/ssh]}]
        [base/off [system] {enable: false} {deps: [base/ssh]}]
    ]
    assert equal (module-readers $modules base/ssh [system]) [base/nftables base/fail2ban] "readers: root's layer"
    assert equal (module-readers $modules base/ssh [link theme]) [base/fail2ban desktop/bar] "readers: the user layer"
    assert equal (module-readers $modules base/nftables [system]) [] "readers: of a module nobody reads"
}

def held-cases []: nothing -> nothing {
    let done = {b/ok: ok, b/failed: failed, b/pending: pending}

    let cases = [
        [name m wants];
        ["no deps" {id: x, deps: [], pending: null} null]
        ["dep ok" {id: x, deps: [b/ok], pending: null} null]
        ["dep outside the run" {id: x, deps: [b/elsewhere], pending: null} null]
        ["dep failed" {id: x, deps: [b/ok b/failed], pending: null} "waits on b/failed (failed)"]
        ["dep pending" {id: x, deps: [b/pending], pending: null} "waits on b/pending (pending)"]
        ["own packages first" {id: x, deps: [b/failed], pending: "packages missing: y"} "packages missing: y"]
        ["row without the fields" {id: x} null]
    ]

    for c in $cases {
        let got = module-held $c.m $done
        assert equal $got $c.wants $"held ($c.name): got ($got | to nuon), wants ($c.wants | to nuon)"
    }
}

# The VM's chain end: core/cli offline, four modules behind it and two behind those; a hold on packages is no network's.
def pending-network-cases []: nothing -> nothing {
    let lines = [
        $"core/cli: ($DNS_TLS_PENDING)"
        "core/tmux: waits on core/cli (pending)"
        "core/wallust: waits on core/cli (pending)"
        "core/btop: waits on core/wallust (pending)"
        "core/yazi: waits on core/wallust (pending), base/x (failed)"
        "base/tor: packages missing: tor"
        "core/z: waits on base/tor (pending)"
        $"core/fetch: (remote-pending 'returned error: 503')"
    ]

    let got = pending-network $lines

    let wants = {
        offline: [$"core/cli: ($DNS_TLS_PENDING)" $"core/fetch: (remote-pending 'returned error: 503')"]
        waiting: [core/tmux core/wallust core/btop core/yazi]
    }

    assert equal $got $wants $"pending-network: got ($got | to nuon)"
    assert equal (pending-network ["base/tor: packages missing: tor"]) {offline: [], waiting: []} "pending-network: no network hold"
    assert equal (pending-network []) {offline: [], waiting: []} "pending-network: nothing pending"
}

# Only what the user layer alone waits on keeps a sync out of root: an open app, not packages or root's own lines.
def user-only-cases []: nothing -> nothing {
    let user = [
        "gaming/steam: steam is open, it overwrites localconfig.vdf on exit"
        $"latex/latex: packages missing: biber; ($MISSING_HINT)"
        "base/both: waits on base/x (pending)"
    ]

    assert equal (pending-user-only $user ["base/both: waits on base/x (pending)"]) [gaming/steam] "user-only: the open app alone"
    assert equal (pending-user-only [] ["a/b: x"]) [] "user-only: nothing pending for the user"
    assert equal (pending-user-only ["a/b: app open"] ["a/b: waits on c/d (pending)"]) [] "user-only: root waits on the same module"
}

def pending-lines-cases []: nothing -> nothing {
    let earlier = ["a/old: packages missing: x" "a/other: packages missing: y"]
    let results = [{id: a/old, ok: true, pending: null} {id: a/new, ok: true, pending: "waits on a/old (failed)"}]

    # dependents an earlier run held behind a failure, not planned by this partial one
    let holds = [
        "c/one: waits on b/fixed (failed)"
        "c/two: waits on b/fixed (failed), b/broken (failed)"
        "c/three: waits on b/elsewhere (pending)"
        "c/four: waits on b/held (pending)"
        "c/five: packages missing: z; dot apply --packages"
    ]

    let partial = [
        {id: b/fixed, ok: true, pending: null} {id: b/broken, ok: false, pending: null}
        {id: b/held, ok: true, pending: "packages missing: q"}
    ]

    let cases = [
        [name earlier results full planned wants];
        ["full run replaces" $earlier $results true [a/old a/new] ["a/new: waits on a/old (failed)"]]
        ["partial keeps the rest" $earlier $results false [a/old a/new] ["a/other: packages missing: y" "a/new: waits on a/old (failed)"]]
        [
            "partial drops holds on modules now ok" $holds $partial false [b/fixed b/broken b/held]
            ["c/two: waits on b/fixed (failed), b/broken (failed)" "c/three: waits on b/elsewhere (pending)" "c/four: waits on b/held (pending)"
                "c/five: packages missing: z; dot apply --packages" "b/held: packages missing: q"]
        ]
    ]

    for c in $cases {
        let got = pending-lines $c.earlier $c.planned $c.results $c.full
        assert equal $got $c.wants $"pending lines ($c.name): got ($got | to nuon), wants ($c.wants | to nuon)"
    }

    # root's config stage plans every module but the early ones, whose lines the install stage wrote just before
    let staged = ["base/pacman: pending, offline" "a/old: packages missing: x"]
    let got = pending-lines $staged [a/old a/new] $results true [base/pacman]
    let wants = ["base/pacman: pending, offline" "a/new: waits on a/old (failed)"]

    assert equal $got $wants $"pending lines full with keep: got ($got | to nuon), wants ($wants | to nuon)"
}

# A fresh dir of executables, each a sh script, for the front of PATH.
def tools-fake [dir: path, scripts: record]: nothing -> path {
    stubs-save $dir $scripts --shebang "#!/bin/sh"
    $dir
}

# pacman -T answers the names not installed and exits 127, -Qg "<group> <member>" for each group with a member installed
const PACMAN_FAKE = 'case "$1" in
-T) shift; code=0; for n; do case "$n" in bash|base-devel) ;; *) echo "$n"; code=127 ;; esac; done; exit $code ;;
-Qg) shift; for n; do [ "$n" = xorg ] && echo "xorg xorg-server" || echo "error: group $n was not found" >&2; done ;;
*) exit 2 ;;
esac'
const PACMAN_BROKEN = 'echo "error: config file /etc/pacman.conf could not be read: No such file or directory" >&2; exit 1'

def absent-cases [work: path]: nothing -> nothing {
    let declared = [
        [id pacman flatpak nix];
        [p/a [bash sbctl xorg gnome] [org.example.Here org.example.Gone] [devenv]]
        [p/b [base-devel] [] [ripgrep]]
    ]

    let listing = {
        pacman: $PACMAN_FAKE
        flatpak: 'printf "org.example.Here\n"'
        nix: 'printf "{\"elements\": {\"devenv\": {}}}\n"'
    }

    let failing = {
        pacman: $PACMAN_FAKE, flatpak: 'echo "flatpak: no session bus" >&2; exit 1'
        nix: 'echo "cannot connect to socket at /nix/var/nix/daemon-socket/socket" >&2; exit 1'
    }

    let cases = [
        [name tools wants];
        ["a group counts when any member is installed" $listing {pacman: [sbctl gnome], flatpak: [org.example.Gone], nix: [ripgrep]}]
        ["a failing listing misses every name of its kind" $failing
            {pacman: [sbctl gnome], flatpak: [org.example.Here org.example.Gone], nix: [devenv ripgrep]}]
        ["a failing pacman misses every declared name" ($listing | update pacman $PACMAN_BROKEN) {
            pacman: [bash sbctl xorg gnome base-devel], flatpak: [org.example.Gone], nix: [ripgrep]
        }]
        ["a missing tool misses every name of its kind" {pacman: $PACMAN_FAKE}
            {pacman: [sbctl gnome], flatpak: [org.example.Here org.example.Gone], nix: [devenv ripgrep]}]
    ]

    for c in ($cases | enumerate) {
        # PATH holds the fakes alone, so a real flatpak or nix never answers
        let fakes = tools-fake ($work | path join $"absent-($c.index)") $c.item.tools
        let got = with-env {PATH: [$fakes]} { packages-absent $declared }
        assert equal $got $c.item.wants $"absent \(($c.item.name)\): got ($got | to nuon), wants ($c.item.wants | to nuon)"
    }

    assert equal (packages-absent ($declared | update pacman [] | update flatpak [] | update nix [])) {pacman: [], flatpak: [], nix: []} (
        "absent: nothing declared misses a name"
    )
}

def alive-cases [work: path]: nothing -> nothing {
    let there = $work | path join there
    touch $there
    let gone = $work | path join gone
    let wants = {$there: true, $gone: false}

    # a batch that answers too few, one that hangs past the probe's bound: each source is probed on its own
    let shells = [
        [name body];
        ["short batch" 'echo y']
        ["batch timed out" 'sleep 30']
    ]

    for s in ($shells | enumerate) {
        let fakes = tools-fake ($work | path join $"alive-($s.index)") {sh: $s.item.body}
        let got = with-env {PATH: [$fakes ...$env.PATH]} { links-alive [$there $gone] }
        assert equal $got $wants $"links alive \(($s.item.name)\): got ($got | to nuon), wants ($wants | to nuon)"
    }

    let got = links-alive [$there $gone]
    assert equal $got $wants $"links alive \(one batch\): got ($got | to nuon), wants ($wants | to nuon)"
    assert equal (links-alive []) {} "links alive: no sources answers something"
}

def remote-pending-cases []: nothing -> nothing {
    let cases = [
        [name error wants];
        ["git 503" "fatal: unable to access 'https://x/': The requested URL returned error: 503" "the remote answered 503, retried on the next apply"]
        ["rate limit" "curl: (22) The requested URL returned error: 429" "the remote answered 429, retried on the next apply"]
        ["rust client" "Caused by: http status: 502" "the remote answered 502, retried on the next apply"]
        ["uv" "HTTP status server error, status code 503 Service Unavailable" "the remote answered 503, retried on the next apply"]
        ["wget" "ERROR 504: Gateway Time-out." "the remote answered 504, retried on the next apply"]
        ["dns" "fatal: unable to access 'https://x/': Could not resolve host: x" "the remote did not resolve, retried on the next apply"]
        ["docker timeout" "Get \"https://registry.example/v2/\": context deadline exceeded" "the remote timed out, retried on the next apply"]
        ["docker client timeout"
            ("Get \"https://registry.example/v2/\": net/http: request canceled while waiting for connection (Client.Timeout exceeded while "
                + "awaiting headers)") "the remote timed out, retried on the next apply"]
        ["uv timeout" "error sending request for url (https://pypi.org/simple/jiter/) / cause: operation timed out"
            "the remote timed out, retried on the next apply"]
        ["git stalled" "fatal: unable to access 'https://x/': Operation too slow. Less than 1024 bytes/sec transferred the last 60 seconds"
            "the remote timed out, retried on the next apply"]
        ["gone" "Caused by: http status: 404" null]
        ["forbidden" "The requested URL returned error: 403" null]
        ["own failure" "blender -c extension build exited 1" null]
        ["a 500 elsewhere" "wrote 5030 bytes" null]
    ]

    for c in $cases {
        let got = remote-pending $c.error
        assert equal $got $c.wants $"remote pending ($c.name): got ($got | to nuon), wants ($c.wants | to nuon)"
    }
}

# meta.native_only: on WSL its verbs are not evaluated and declare nothing, other verbs and form factors evaluate.
def native-only-cases [work: path]: nothing -> nothing {
    let dir = $work | path join native-only
    mkdir $dir

    "use module.nu *\nexport def link [cfg: record] { file-text /x \"x\" }\nexport def system [cfg: record] { file-text /y \"y\" }\n"
        | save --force ($dir | path join mod.nu)

    let mods = [{id: n/native, dir: $dir, meta: {native_only: [system]}} {id: n/plain, dir: $dir, meta: {}}]
    let cfgs = {n/native: {}, n/plain: {}}

    let targets = {|ff verb|
        with-env {FORM_FACTOR: $ff, XDG_STATE_HOME: ($work | path join state)} { modules-eval $mods $verb $cfgs [] }
        | each {|r| assert $r.ok $"native-only ($ff) ($verb): ($r.id) failed: ($r.error)"; {id: $r.id, targets: ($r.decls | get target)} }
    }

    let cases = [
        [ff verb wants];
        [wsl system [[id targets]; [n/native []] [n/plain [/y]]]]
        [wsl link [[id targets]; [n/native [/x]] [n/plain [/x]]]]
        [desktop system [[id targets]; [n/native [/y]] [n/plain [/y]]]]
    ]

    for c in $cases {
        let got = do $targets $c.ff $c.verb
        assert equal $got $c.wants $"native-only ($c.ff) ($c.verb): got ($got | to nuon), wants ($c.wants | to nuon)"
    }
}

# A changed, deleted and new key, with the secrets' own git and without, where only the gitlink is seen.
def secrets-stamp-cases [work: path]: nothing -> nothing {
    for own_git in [true false] {
        let repo = $work | path join $"stamp-repo-($own_git)"
        let keys = $repo | path join configs secrets keys

        mkdir $keys
        ^git -C $repo init --quiet
        "a" | save ($keys | path join a)
        "b" | save ($keys | path join b)
        let secrets = $repo | path join configs secrets

        if $own_git {
            ^git -C $secrets init --quiet
            ^git -C $secrets add --all
            ^git -C $secrets -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null commit --quiet --message init
        } else {
            ^git -C $repo update-index --add --cacheinfo $"160000,($SUBMODULE_COMMIT),configs/secrets"
        }

        let stamp = {|| with-env {DOTFILES_SECRETS: ""} { secrets-stamp $repo } }
        let clean = do $stamp

        assert equal (do $stamp) $clean $"stamp own git ($own_git): unchanged keys, same stamp"
        "a2" | save --force ($keys | path join a)
        let edited = do $stamp
        assert ($edited != $clean) $"stamp own git ($own_git): an edited key moves it"
        rm ($keys | path join b)
        let deleted = do $stamp
        assert ($deleted != $edited) $"stamp own git ($own_git): a deleted key moves it"
        "c" | save ($keys | path join c)
        assert ((do $stamp) != $deleted) $"stamp own git ($own_git): a new key moves it"
    }

    assert equal (with-env {DOTFILES_SECRETS: ""} { secrets-stamp ($work | path join stamp-none) }) "" "stamp: no keys/, empty stamp"
}

# A module's imports outside its dir, followed through a shared file into one that imports nothing, read once.
def imports-closed-cases [work: path]: nothing -> nothing {
    let root = $work | path join imports-closed
    let dir = $root | path join module
    let shared = $root | path join shared
    mkdir $dir $shared
    "use inner.nu\nuse ../shared/x.nu\n" | save --force ($dir | path join mod.nu)
    "export def f [] { 1 }\n" | save --force ($dir | path join inner.nu)
    "use y.nu\n" | save --force ($shared | path join x.nu)
    "export def g [] { 2 }\n" | save --force ($shared | path join y.nu)
    let mapped = {$dir: true}

    let closed = imports-closed (imports-map [$dir]) $mapped
    let x = $shared | path join x.nu
    let y = $shared | path join y.nu
    assert equal ($closed | get --optional $x) [$y] "imports-closed: the shared file's import read"
    assert equal ($closed | get --optional $y) [] "imports-closed: a file importing nothing maps to none"
    assert (($closed | get --optional ($dir | path join inner.nu)) == null) "imports-closed: a mapped dir's file is the map's, not read"

    let outside = imports-outside $dir {$dir: [($dir | path join mod.nu)]} $closed
    assert equal $outside ([$x $y] | sort) "imports-outside: followed through the shared file"
}

# Only what a module's evaluation loads counts: an edit to bench.nu re-evaluates nothing, one to state.nu all.
def lib-stamp-cases [work: path]: nothing -> nothing {
    let dir = $work | path join lib-stamp-module
    mkdir $dir
    "use module.nu *\nuse ini.nu\nexport def link [cfg: record] { [] }\n" | save --force ($dir | path join mod.nu)
    let stamp = [module.nu state.nu ini.nu cause.nu bench.nu interruptible.sh pipeline.nu] | each { $"($in) 1 2" } | str join "\n"
    let kept = lib-stamp $stamp [$dir] | lines | each { split row " " | first }

    for f in [module.nu state.nu ini.nu cause.nu] { assert ($f in $kept) $"lib stamp: ($f) dropped, kept ($kept | to nuon)" }
    for f in [bench.nu interruptible.sh pipeline.nu] { assert ($f not-in $kept) $"lib stamp: ($f) kept, kept ($kept | to nuon)" }
    let bare = lib-stamp $stamp [] | lines | each { split row " " | first }
    assert ("ini.nu" not-in $bare) $"lib stamp: ini.nu kept with no module importing it, kept ($bare | to nuon)"
}

# Runs when its record is missing, a watched path changed, forced or after a failure; never for a disabled owner.
def barrier-cases [work: path]: nothing -> nothing {
    let dir = $work | path join barrier-module
    mkdir $dir
    let count = $work | path join barrier-count
    let watched = $work | path join barrier-watched
    let fail = $work | path join barrier-fail

    "one" | save --force $watched

    $"export def rebuild [] { if \(($fail | to nuon) | path exists\) { error make {msg: failing} }; \"x\\n\" | save --append ($count | to nuon) }\n"
    | save --force ($dir | path join mod.nu)

    let owner = {id: test/barrier, dir: $dir, broken: false, cfg: {enable: true}, meta: {barrier: {run: rebuild, watch: [$watched]}}}
    let ctx = {modules: [$owner], platform: {facts: {dot_test: true}}, layer: user}
    let runs = {|| if ($count | path exists) { open --raw $count | lines | length } else { 0 } }

    with-env {XDG_STATE_HOME: ($work | path join barrier-state), DOT_RUN_ID: "", DOT_RUN_FILE: "", FAILURES_FILE: ""} {
        barriers-run $ctx false | ignore
        assert equal (do $runs) 1 "a barrier with no record did not run"
        barriers-run $ctx false | ignore
        assert equal (do $runs) 1 "a barrier ran with nothing changed"
        "two" | save --force $watched
        barriers-run $ctx false | ignore
        assert equal (do $runs) 2 "a changed watched path did not run the barrier"
        barriers-run $ctx true | ignore
        assert equal (do $runs) 3 "a forced barrier did not run"
        touch $fail
        let failed = barriers-run $ctx true | first
        assert (not $failed.ok) "a failing barrier reported ok"
        rm $fail
        barriers-run $ctx false | ignore
        assert equal (do $runs) 4 "a barrier that failed last time did not run again"
        let off = $ctx | update modules [($owner | update cfg.enable false)]
        barriers-run $off true | ignore
        assert equal (do $runs) 4 "a disabled owner's barrier ran"
    }
}

# A module past --timeout is killed at its bound and fails, one beside it goes through, its dependent waits.
def timeout-cases [work: path]: nothing -> nothing {
    let ctx = {repo: $work, modules: [], platform: {facts: {dot_test: true}}, layer: user}
    let seen = {paths: {}, units: {}}

    let row = {|id: string, seconds: string, deps: list<string>|
        let actions = plan-module $id [(exec sleep [sleep $seconds])] {seen: $seen, repo: $work}

        {
            id: $id, dir: $work, meta: {}, after: $deps, deps: $deps, serial: false, lock: null, force: false, pending: null
            native: true, skipped: false, input: x, prev: [], actions: $actions, error: null
        }
    }

    let planned = [(do $row test/hung "30" []) (do $row test/quick "0" []) (do $row test/after "0" [test/hung])]

    let ran = with-env {XDG_STATE_HOME: ($work | path join timeout-state), TMPDIR: $work, DOT_RUN_ID: "", DOT_RUN_FILE: "", FAILURES_FILE: ""} {
        let start = date now
        let results = pipeline-apply $ctx $planned theme $TIMEOUT_JOBS --timeout $TIMEOUT_BOUND
        {results: $results, took: ((date now) - $start)}
    }

    let result = {|id| $ran.results | where id == $id | first }
    assert equal ((do $result test/hung) | select ok error) {ok: false, error: $"timed out after ($TIMEOUT_BOUND)"} "timeout: the hung module"
    assert ((do $result test/quick).ok) "timeout: the module beside the hung one failed"
    assert equal (do $result test/after).pending "waits on test/hung (failed)" "timeout: the dependent of the hung module"
    assert ($ran.took >= $TIMEOUT_BOUND and $ran.took < $TIMEOUT_TOOK_MAX) $"timeout: took ($ran.took) at a bound of ($TIMEOUT_BOUND)"
}

# A file another module's record holds is forgotten, not removed, when its old module drops it and that one is not evaluated.
def orphan-claim-cases [work: path]: nothing -> nothing {
    let dir = $work | path join orphan-claim
    let moved = $work | path join orphan-moved
    let kept = $work | path join orphan-kept
    mkdir $dir
    "x" | save --force $moved

    $"use module.nu *\nexport def link [cfg: record] { file-text ($kept | to nuon) \"k\" }\n" | save --force ($dir | path join mod.nu)

    let old = {kind: file, target: $moved, hash: ("x" | hash sha256), mode: null}
    let ctx = {repo: $work, layer: user, platform: {facts: {dot_test: true}}}
    let mods = [{id: o/old, dir: $dir, meta: {}, cfg: {enable: true}}]
    let state = $work | path join orphan-state
    let kind_of = {|| eval-plan $ctx $mods {verb: link, prev: {o/old: [$old]}} | first | get actions | where target == $moved | get kind }

    with-env {XDG_STATE_HOME: $state} {
        assert equal (do $kind_of) [remove] "an orphan no other module records was not removed"
        # a replan: another module planned this run declares it, its record does not hold it yet
        let alongside = [{id: o/new, targets: [$moved], keys: []}]
        let replanned = eval-plan $ctx $mods {verb: link, prev: {o/old: [$old]}, claims: $alongside}
            | first | get actions | where target == $moved | get kind
        assert equal $replanned [forget] "a replan removed an orphan another planned module declares"
        mkdir ($state | path join dotfiles modules o new)
        {input: "", outputs: [$old]} | to nuon | save --force ($state | path join dotfiles modules o new link.nuon)
        assert equal (do $kind_of) [forget] "an orphan another module's record holds was removed"
    }

    # the file went from the module's link verb to its theme verb, which holds it now
    with-env {XDG_STATE_HOME: ($work | path join orphan-verb-state)} {
        let own = $env.XDG_STATE_HOME | path join dotfiles modules o old
        mkdir $own
        {input: "", outputs: [$old]} | to nuon | save --force ($own | path join apply.nuon)
        assert equal (do $kind_of) [remove] "apply repeats link's files, its record kept an orphan of link's"
        {input: "", outputs: [$old]} | to nuon | save --force ($own | path join theme.nuon)
        assert equal (do $kind_of) [forget] "an orphan of link that the module's theme verb holds was removed"
    }

    let shared = $work | path join orphan-shared.json
    '{"x": 1}' | save --force $shared
    let merged = {kind: json, target: $shared, hash: null, keys: [{path: [x], set: {value: 1}, before: {absent: true}}]}
    let json_state = $work | path join orphan-json-state
    let json_kind_of = {|| eval-plan $ctx $mods {verb: link, prev: {o/old: [$merged]}} | first | get actions | where target == $shared | get kind }

    with-env {XDG_STATE_HOME: $json_state} {
        assert equal (do $json_kind_of) [unmerge] "an orphan key no other module records was not unmerged"
        let alongside = [{id: o/new, targets: [], keys: [{id: o/new, target: $shared, path: [x]}]}]
        let replanned = eval-plan $ctx $mods {verb: link, prev: {o/old: [$merged]}, claims: $alongside}
            | first | get actions | where target == $shared | get kind
        assert equal $replanned [forget] "a replan unmerged an orphan key another planned module declares"
        mkdir ($json_state | path join dotfiles modules o new)
        {input: "", outputs: [$merged]} | to nuon | save --force ($json_state | path join dotfiles modules o new link.nuon)
        assert equal (do $json_kind_of) [forget] "an orphan key another module's record holds was unmerged"
    }
}

# Two modules writing one target fail by name, evaluated together or one of them unchanged; a unit both want alike is fine.
def clash-cases [work: path]: nothing -> nothing {
    let unit = {|id, state| {id: $id, decls: [{kind: unit, target: x.service, state: $state}]} }
    let file = {|id, target| {id: $id, decls: [{kind: file, target: $target}]} }

    let cases = [
        [name declared settled wants];
        ["apart" [(do $file a/a /x) (do $file a/b /y)] [] []]
        ["one file" [(do $file a/a /x) (do $file a/b /x) (do $file a/c /z)] [] [a/a a/b]]
        ["one file, its other module unchanged" [(do $file a/a /x)] [(do $file a/b /x)] [a/a]]
        ["a unit in one state" [(do $unit a/a enabled) (do $unit a/b enabled)] [] []]
        ["a unit in two states" [(do $unit a/a enabled) (do $unit a/b disabled)] [] [a/a a/b]]
    ]

    for c in $cases {
        let got = target-clashes $c.declared $c.settled
        assert equal ($got | columns) $c.wants $"clash, ($c.name): ($got | to nuon)"
        assert ($got | values | all {|why| ["a/a" "a/b"] | all { $in in $why } }) $"clash, ($c.name): a module unnamed: ($got | to nuon)"
    }

    let target = $work | path join clash-target
    let mods = [one two] | each {|name|
        let dir = $work | path join $"clash-($name)"
        mkdir $dir
        $"use module.nu *\nexport def link [cfg: record] { file-text ($target | to nuon) ($name) }\n" | save ($dir | path join mod.nu)
        {id: $"c/($name)", dir: $dir, meta: {}, cfg: {enable: true}}
    }
    let ctx = {repo: $work, layer: user, platform: {facts: {dot_test: true}}}
    let rows = eval-plan $ctx $mods {verb: link, prev: {c/one: [], c/two: []}}
    assert ($rows | all {|r| ($r.actions | is-empty) and ([$target c/one c/two] | all { $in in ($r.error | default "") }) }) (
        $"two modules over one file planned: ($rows | select id error | to nuon)")
}

# Only an input seen while root held the same converged record skips evaluation; a root run since ends the skip.
def converged-cases []: nothing -> nothing {
    let cases = [
        [name input recorded converged wants];
        ["the layer's own record" a a null true]
        ["changed since the layer's record" b a null false]
        ["seen with this record" b a {input: b, root: a} true]
        ["seen, but changed since" c a {input: b, root: a} false]
        ["seen, but root recorded it again since" b r {input: b, root: a} false]
        ["seen, but root recorded it not converged" b "" {input: b, root: ""} false]
        ["an older file's bare input" b a b false]
        ["never recorded, never seen" b "" null false]
    ]

    for c in $cases {
        let got = input-converged $c.input $c.recorded $c.converged
        assert equal $got $c.wants $"converged ($c.name): got ($got)"
    }
}

# On stderr at INFO, through log-debug at DEBUG, none above; never an INFO record in the run file.
def progress-cases [work: path]: nothing -> nothing {
    let run_file = $work | path join progress.jsonl

    let cases = [
        [name level wants];
        ["default" null "dot: system layer: reading modules"]
        ["info" INFO "dot: system layer: reading modules"]
        ["unknown level ranks as info" loud "dot: system layer: reading modules"]
        ["debug" DEBUG "dot: debug: system layer: reading modules"]
        ["warn" WARN ""]
    ]

    for c in $cases {
        rm --force $run_file
        let env_vars = {LOG_TAG: dot, DOT_RUN_FILE: $run_file, DOT_RUN_ID: test, DOT_LOG: $c.level}
        let code = "use pipeline.nu [pipeline-progress]; pipeline-progress 'system layer: reading modules'"
        let run = with-env $env_vars { ^$nu.current-exe --no-config-file -I $env.FILE_PWD -c $code | complete }

        assert equal $run.exit_code 0 $"progress ($c.name): ($run.stderr)"
        assert equal ($run.stderr | str trim) $c.wants $"progress ($c.name): stderr"
        assert equal $run.stdout "" $"progress ($c.name): stdout"
        let levels = open --raw $run_file | lines | each { from json | get level }
        assert equal $levels [DEBUG] $"progress ($c.name): recorded"
    }
}

def main [] {
    let work = mktemp --directory --tmpdir dot-pipeline-test-XXXXXX
    # the user's git config (commit.gpgsign, a template dir) stays out of the scratch repos
    $env.GIT_CONFIG_GLOBAL = "/dev/null"
    $env.GIT_CONFIG_SYSTEM = "/dev/null"
    gate-cases
    readers-cases
    held-cases
    pending-lines-cases
    user-only-cases
    pending-network-cases
    absent-cases $work
    alive-cases $work
    remote-pending-cases
    native-only-cases $work
    secrets-stamp-cases $work
    lib-stamp-cases $work
    imports-closed-cases $work
    barrier-cases $work
    timeout-cases $work
    orphan-claim-cases $work
    clash-cases $work
    converged-cases
    progress-cases $work
    rm --recursive --force $work
}
