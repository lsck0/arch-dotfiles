#!/usr/bin/env -S nu --no-config-file
# Whole runs against stubs: a hostile argument stays one literal, the repo is untouched, enforce cancels once busy.

use scripts/offload.nu [
    args-parse name-safe job-id job-id-valid ref-source ref-result sh-quote remote-command forward-spec request-valid
]

use std/assert
use checks.nu [stubs-save]

const SCRIPT = path self scripts/offload.nu
const COMMIT = "0123456789abcdef0123456789abcdef01234567"
const WORKER = path self scripts/worker.nu

def pure-check [] {
    let parses = [
        [argv untracked detach command];
        [[make] false false [make]]
        [[-u -d cargo build] true true [cargo build]]
        [[--untracked -- -weird] true false [-weird]]
        [[cargo build --detach] false false [cargo build --detach]]
        [[-- ls -la] false false [ls -la]]
    ]

    for c in $parses { assert equal (args-parse $c.argv) ($c | select untracked detach command) $"args-parse ($c.argv | to nuon)" }
    for bad in [[] [-d] [--] [-x make]] { assert error { args-parse $bad } $"args-parse ($bad | to nuon) passed" }

    let names = [
        [name want];
        [arch-dotfiles arch-dotfiles]
        ["My Repo (old)" my-repo-old]
        [".." repo]
        ["../../etc" etc]
        ["luca-notebook" luca-notebook]
        ["a'b;c" a-b-c]
        ["a..b" a.b]
    ]
    for c in $names { assert equal (name-safe $c.name) $c.want $"name-safe ($c.name)" }

    let job = job-id arch-dotfiles (2026-11-16T14:22:33 | into datetime) 0a1b
    assert equal $job "arch-dotfiles-1116-142233-0a1b"
    let ids = [
        [job valid];
        [$job true]
        ["a..b" false]
        ["../x" false]
        ["-x" false]
        ["x y" false]
        ["X" false]
        [("a" | fill --width 65 --character a) false]
    ]
    for c in $ids { assert equal (job-id-valid $c.job) $c.valid $"job-id-valid ($c.job)" }
    assert equal (ref-source $job) $"refs/offload/($job)/source"
    assert equal (ref-result $job) $"refs/offload/($job)/result"

    # every word comes back from sh exactly as it went in
    let words = ["plain" "two words" "it's" "$(touch pwned)" "`id`" "a\"b" "back\\slash" "" "'" "*" "~" "x;y|z&"]
    for w in $words { assert equal (^sh -c $"printf %s (sh-quote $w)") $w $"sh-quote ($w | to nuon)" }
    assert equal (remote-command [.local/bin/offload host start "it's"]) "'.local/bin/offload' 'host' 'start' 'it'\\''s'"

    let forwards = {forwards: {ollama: 11434, vllm: 8000}}
    assert equal (forward-spec $forwards ollama) "127.0.0.1:11434:127.0.0.1:11434" "forward-spec default port"
    assert equal (forward-spec $forwards vllm 9000) "127.0.0.1:9000:127.0.0.1:8000" "forward-spec local port"
    assert error { forward-spec $forwards sshd } "forward-spec took an unknown service"

    let request = {job: $job, client: luca-notebook, slug: arch-dotfiles, kind: run, commit: $COMMIT, command: [make]}
    let requests = [
        [request valid];
        [$request true]
        [($request | update kind agent | update command []) true]
        [($request | update command []) false]
        [($request | update client "../x") false]
        [($request | update slug "a b") false]
        [($request | update job "../../x") false]
        [($request | update kind shell) false]
        [($request | update commit HEAD) false]
        [($request | update command [make 1]) false]
        [($request | reject commit) false]
    ]
    for c in $requests { assert equal (request-valid $c.request) $c.valid $"request-valid ($c.request | to nuon)" }
}

# ssh runs the line through sh in the scratch home (-O check: no shared connection); STUB_STOP_FAIL fails a stop.
def stubs-write [bin: path] {
    let stubs = {
        systemd-run: '#!/bin/sh
dir=.; log=/dev/null
while [ $# -gt 0 ]; do
  case $1 in
    --working-directory=*) dir=${1#*=} ;;
    --property=StandardOutput=append:*) log=${1#*append:} ;;
    --*) ;;
    *) break ;;
  esac
  shift
done
cd "$dir" && "$@" >>"$log" 2>&1
exit 0'
        systemd-inhibit: '#!/bin/sh
while [ $# -gt 0 ]; do case $1 in --*) shift ;; *) break ;; esac; done
exec "$@"'
        systemctl: '#!/bin/sh
case "$*" in
  *list-units*) [ -n "$STUB_ACTIVE" ] && echo "$STUB_ACTIVE loaded active running offload" ;;
  *show*) echo 0 ;;
  *stop*)
    echo "$*" >>"$STUB_STOPS"
    if [ -n "$STUB_STOP_FAIL" ]; then echo "stop job timed out" >&2; exit 1; fi ;;
esac
exit 0'
        knock: "#!/bin/sh\nexit 0"
        nc: "#!/bin/sh\nexit 0"
        ssh: '#!/bin/sh
while [ $# -gt 0 ]; do
  case $1 in
    -O) exit 1 ;;
    -p|-o|-i|-L) shift 2 ;;
    -t|-N) shift ;;
    *) break ;;
  esac
done
shift
cd "$HOME" && exec sh -c "$*"'
    }

    stubs-save $bin $stubs
}

def config-write [scratch: path, role: string] {
    let dir = $scratch | path join config offload
    mkdir $dir

    {
        role: $role, host: "192.0.2.1", port: 2222, knock: [1 2 3], router: null, router_tunnel: null
        forwards: {ollama: 11434}
    } | to nuon | save --force ($dir | path join config.nuon)
}

# offload (--worker: the worker's entry) in the repo with the scratch environment; stdout, stderr and the exit code.
def offload-run [scratch: path, repo: path, args: list<string>, input: string = "", --worker]: nothing -> record {
    let env_scratch = {
        HOME: ($scratch | path join home)
        XDG_CONFIG_HOME: ($scratch | path join config)
        XDG_STATE_HOME: ($scratch | path join state)
        XDG_RUNTIME_DIR: ($scratch | path join run)
        OFFLOAD_ROOT: ($scratch | path join root)
        PATH: ([($scratch | path join bin)] ++ $env.PATH)
    }

    with-env $env_scratch {
        # a run over ssh (lint on another machine) must still count as this desktop's own client, which needs no consent
        hide-env --ignore-errors SSH_CONNECTION
        cd $repo
        $input | ^$nu.current-exe --no-config-file --stdin (if $worker { $WORKER } else { $SCRIPT }) ...$args | complete
    }
}

def repo-state [repo: path]: nothing -> record {
    {
        head: (^git -C $repo rev-parse HEAD | str trim)
        index: (^git -C $repo diff --cached --name-only | str trim)
        status: (^git -C $repo status --porcelain | str trim)
        refs: (^git -C $repo for-each-ref --format "%(refname)" refs/heads | str trim)
    }
}

# The snapshot carries tracked and staged changes but not untracked files; fetch brings the worktree back as a ref.
def flow-check [scratch: path, repo: path, role: string] {
    config-write $scratch $role
    let before = repo-state $repo
    let script = 'cat tracked.txt staged.txt; test ! -e untracked.txt && echo clean; echo made > result.txt; exit 3'
    let started = offload-run $scratch $repo [--detach -- sh -c $script]
    assert equal $started.exit_code 0 $"($role): start: ($started.stderr)"
    let job = $started.stdout | str trim

    assert (job-id-valid $job) $"($role): start printed ($job | to nuon)"

    let attached = offload-run $scratch $repo [attach $job]
    assert equal $attached.exit_code 3 $"($role): attach: ($attached.stderr)"
    assert equal $attached.stdout "changed\nstaged\nclean\n" $"($role): attach output"

    let listed = offload-run $scratch $repo [host ls]
    let row = $listed.stdout | from nuon | where job == $job
    assert equal ($row | get state) ["exit 3"] $"($role): host ls ($listed.stdout)"

    let fetched = offload-run $scratch $repo [fetch $job]
    assert equal $fetched.exit_code 0 $"($role): fetch: ($fetched.stderr)"
    assert equal (^git -C $repo show $"(ref-result $job):result.txt" | str trim) "made" $"($role): result ref"

    let unpacked = offload-run $scratch $repo [fetch $job result.txt]
    assert equal $unpacked.exit_code 0 $"($role): fetch of a path: ($unpacked.stderr)"
    assert equal (open --raw ($repo | path join result.txt) | str trim) "made" $"($role): fetch of a path"
    rm ($repo | path join result.txt)
    let escape = offload-run $scratch $repo [fetch $job ../outside]
    assert ($escape.exit_code != 0) $"($role): fetch took ../outside"

    assert equal (repo-state $repo) $before $"($role): the repo changed"

    # one hostile word stays one literal argument on the target
    let hostile = "'; touch pwned; echo '"
    let word = offload-run $scratch $repo [--detach -- printf "%s|" $hostile '$(touch pwned2)']
    let shown = offload-run $scratch $repo [attach ($word.stdout | str trim)]
    assert equal $shown.stdout $"($hostile)|$\(touch pwned2\)|" $"($role): hostile argument"
    assert equal (glob ($scratch | path join "**/pwned*")) [] $"($role): the argument ran"
}

# An agent's worktree past the job's commit, then dirty: fetch still brings each job's worktree back.
def agent-check [scratch: path, repo: path] {
    config-write $scratch target
    let client = "test-client"
    let bare = (offload-run $scratch $repo [host init $client repo]).stdout | from nuon | get bare
    let commit = ^git -C $repo rev-parse HEAD | str trim
    let jobs = [a1 a2] | each {|nonce| job-id repo (date now) $nonce }
    for job in $jobs { ^git -C $repo push --no-verify --quiet $bare $"($commit):(ref-source $job)" }
    let request = {job: $jobs.0, client: $client, slug: repo, kind: agent, commit: $commit, command: []}
    let refused = offload-run $scratch $repo [host start] ($request | to nuon)
    assert ($refused.exit_code != 0 and $refused.stderr =~ "cannot ask") $"agent: an unknown device started: ($refused.stderr)"
    let trust = $scratch | path join root var lib offload trust
    mkdir $trust
    {device: $client, since: (date now)} | to nuon | save ($trust | path join $"($client).nuon")
    let gate = $scratch | path join root run offload gate
    mkdir $gate
    {gamemode: true, obs: false} | to json | save ($gate | path join 1000.json)
    let busy = offload-run $scratch $repo [host start] ($request | to nuon)
    assert ($busy.exit_code != 0 and $busy.stderr =~ "gamemode") $"agent: started while a game runs: ($busy.stderr)"
    rm ($gate | path join 1000.json)
    let started = offload-run $scratch $repo [host start] ($request | to nuon)
    assert equal $started.exit_code 0 $"agent: start: ($started.stderr)"
    let worktree = $started.stdout | from nuon | get worktree
    "committed\n" | save ($worktree | path join agent.txt)
    ^git -C $worktree add agent.txt
    ^git -C $worktree -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit --quiet -m agent
    "dirty\n" | save ($worktree | path join dirty.txt)
    let again = offload-run $scratch $repo [host start] ($request | update job $jobs.1 | to nuon)
    assert ($again.exit_code == 0 and ($again.stdout | from nuon | get note) != null) $"agent: second start: ($again.stderr)"

    for job in $jobs {
        let fetched = offload-run $scratch $repo [fetch $job]
        assert equal $fetched.exit_code 0 $"agent: fetch ($job): ($fetched.stderr)"
        let files = [agent.txt dirty.txt] | each {|f| ^git -C $repo show $"(ref-result $job):($f)" | str trim }
        assert equal $files [committed dirty] $"agent: ($job)'s result ref"
    }
}

# enforce leaves an idle run, cancels it with the busy reason once a game runs; a unit that does not stop fails enforce.
def enforce-check [scratch: path, repo: path] {
    config-write $scratch target
    let started = offload-run $scratch $repo [--detach -- "true"]
    assert equal $started.exit_code 0 $"enforce: start: ($started.stderr)"
    let job = $started.stdout | str trim
    let dir = $scratch | path join state offload jobs $job
    rm ($dir | path join exit)
    let stops = $scratch | path join stops
    let unit = $"offload-($job).service"
    let gate = $scratch | path join root run offload gate
    mkdir $gate
    let enforce = {|| offload-run $scratch $repo [enforce] --worker }

    with-env {STUB_ACTIVE: $unit, STUB_STOPS: $stops} {
        let idle = do $enforce
        assert equal $idle.exit_code 0 $"enforce: idle: ($idle.stderr)"
        assert not ($dir | path join cancelled | path exists) "enforce: cancelled a run while idle"
        assert not ($stops | path exists) "enforce: stopped a unit while idle"

        {gamemode: true, obs: false} | to json | save ($gate | path join 1000.json)
        let busy = do $enforce
        assert equal $busy.exit_code 0 $"enforce: busy: ($busy.stderr)"
        assert ($busy.stderr =~ $"cancelled ($job): desktop busy: a game runs in gamemode") $"enforce: not logged: ($busy.stderr)"
        assert ((open --raw $stops) =~ $"stop ($unit)") $"enforce: the run's unit was not stopped: (open --raw $stops)"
    }
    let reason = open --raw ($dir | path join cancelled) | str trim
    assert equal $reason "desktop busy: a game runs in gamemode" "enforce: the run's cancel reason"
    let row = (offload-run $scratch $repo [host ls]).stdout | from nuon | where job == $job
    assert equal ($row | select state reason) [{state: cancelled, reason: $reason}] "enforce: host ls of the cancelled run"
    let attached = offload-run $scratch $repo [attach $job]
    assert ($attached.exit_code == 1 and $attached.stderr =~ $"($job) was cancelled: desktop busy") $"enforce: attach: ($attached.stderr)"

    rm ($dir | path join cancelled)
    with-env {STUB_ACTIVE: $unit, STUB_STOPS: $stops, STUB_STOP_FAIL: "1"} {
        let stuck = do $enforce
        assert ($stuck.exit_code == 1 and $stuck.stderr =~ "not stopped within") $"enforce: a stuck unit passed: ($stuck.stderr)"
    }
    rm --recursive --force $gate
}

def main [] {
    pure-check
    if (which git sh tar | length) < 3 { print --stderr "offload.test: skipped the runs: needs git, sh and tar"; return }
    let scratch = mktemp --directory --tmpdir offload-test-XXXXXX
    stubs-write ($scratch | path join bin)
    let home_bin = $scratch | path join home .local bin
    mkdir $home_bin
    ^ln -s $SCRIPT ($home_bin | path join offload)

    mkdir ($scratch | path join run)

    let repo = $scratch | path join repo
    mkdir $repo
    ^git -C $repo init --quiet
    "original\n" | save ($repo | path join tracked.txt)
    ^git -C $repo add tracked.txt
    ^git -C $repo -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit --quiet -m init
    "changed\n" | save --force ($repo | path join tracked.txt)
    "new\n" | save ($repo | path join untracked.txt)
    "staged\n" | save ($repo | path join staged.txt)
    ^git -C $repo add staged.txt

    flow-check $scratch $repo target
    flow-check $scratch $repo client
    agent-check $scratch $repo
    enforce-check $scratch $repo
    rm --recursive --force $scratch
}
