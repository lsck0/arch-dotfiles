#!/usr/bin/env -S nu --no-config-file --stdin
# offload: runs work on the target from a client; user-given input goes as nuon on stdin, never through the remote shell

use std/assert

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib secrets.nu) [secret-is-plaintext]
use ($REPO | path join scripts lib state.nu) [xdg file-trim]
use ($REPO | path join scripts lib usage.nu) [die]

use ($REPO | path join configs programming offload scripts worker.nu) [
    admit job-cancel job-cancelled metrics-update metrics-finished path-inside-valid peak-mib units-active unit-name
    DEVICE SLICE NICE IO_WEIGHT JOB_FILE JOB_ID LOG_FILE EXIT_FILE KIND_RUN KIND_AGENT RUN_DATE_DIGITS
]

use ($REPO | path join configs programming offload scripts consent.nu) [trust-list trust-revoke]
use ($REPO | path join configs base ssh scripts wake.nu) [host-reach host-wake knock-open]

export const OFFLOAD_ROLE_TARGET = "target"
export const OFFLOAD_ROLE_CLIENT = "client"
export const OFFLOAD_ROLES = [$OFFLOAD_ROLE_TARGET $OFFLOAD_ROLE_CLIENT]

const CONFIG = [offload config.nuon]
const LOOPBACK = "127.0.0.1"
const PROBE_TRIES = 2
const CONTROL_PERSIST_S = 60
const SERVER_ALIVE_S = 15

# relative to the target's home, where an ssh command starts
const TARGET_COMMAND = ".local/bin/offload"
const HERDR_OPEN = ".local/bin/herdr-open"
const HERDR_POLLS = 100
const HERDR_POLL_INTERVAL = 100ms
# the worker's protocol entry, installed by the system verb on the target
export const OFFLOAD_WORKER = "/usr/local/lib/offload/worker.nu"
const REF_PREFIX = "refs/offload"
# finished jobs kept on the target with their logs and refs; older ones go when a new one starts
const JOBS_KEPT = 50
const KINDS = [$KIND_RUN $KIND_AGENT]
# offload host's verbs; the terminal ones take over the caller's, the others answer in nuon
const HOST_VERBS = [init start ls stop snapshot tar attach agent]
const HOST_VERBS_TERMINAL = [attach agent]
const HOST_VERBS_INPUT = [start tar]
const HOST_VERBS_JOB = [stop snapshot tar attach agent]
const DIRS = [jobs repos]
const PORT_MAX = 65535
const AGENT_SUFFIX = ".agent"
const NAME_MAX = 40
const NAME_FALLBACK = "repo"
const COMMIT = '^[0-9a-f]{40}([0-9a-f]{24})?$'
const TARGET_PATH = '^/[A-Za-z0-9._/-]+$'
const STAMP_FORMAT = "%m%d-%H%M%S"
const NONCE_BYTES = 2
const SNAPSHOT_MESSAGE = "offload snapshot"

const SNAPSHOT_IDENTITY = {
    GIT_AUTHOR_NAME: offload, GIT_AUTHOR_EMAIL: "offload@localhost"
    GIT_COMMITTER_NAME: offload, GIT_COMMITTER_EMAIL: "offload@localhost"
}

const EXIT_NOT_FOUND = 127

const USAGE = "usage: offload [-u|--untracked] [-d|--detach] [--] <command...>
       offload attach|stop|fetch <job> [paths...]
       offload ls | status | agent [--untracked] | forward <service> [--port <n>]
       offload worker <device> '<verb> [arg]' | trust [--json] | trust revoke <device>"

# The leading flags of a run, up to the command or a `--`.
export def args-parse [argv: list<string>]: nothing -> record<untracked: bool, detach: bool, command: list<string>> {
    mut untracked = false
    mut detach = false
    mut rest = $argv

    while ($rest | is-not-empty) {
        let arg = $rest | first

        if $arg == "--" {
            $rest = $rest | skip 1
            break
        }

        if not ($arg | str starts-with "-") { break }

        match $arg {
            "--untracked" | "-u" => { $untracked = true }
            "--detach" | "-d" => { $detach = true }
            _ => { error make {msg: $"unknown flag ($arg); a command starting with - goes after --"} }
        }

        $rest = $rest | skip 1
    }

    if ($rest | is-empty) { error make {msg: "no command"} }

    {untracked: $untracked, detach: $detach, command: $rest}
}

# A host or repo name as a unit, ref and path part: lowercase, runs of anything else one dash.
export def name-safe [name: string]: nothing -> string {
    # job-id-valid refuses "..", so a name keeps one dot of a run
    let safe = $name | str lowercase | str replace --all --regex '[^a-z0-9._-]+' '-' | str replace --all --regex '\.{2,}' '.'
        | str replace --regex '^[._-]+' '' | str substring 0..<$NAME_MAX | str replace --regex '[._-]+$' ''
    let safe = if $safe == "" { $NAME_FALLBACK } else { $safe }
    assert ($safe =~ '^[a-z0-9]([a-z0-9._-]*[a-z0-9])?$') $"name-safe: ($name | to nuon) gave ($safe | to nuon)"
    assert not ($safe | str contains "..") $"name-safe: no job id may hold ($safe)"
    assert (($safe | str length) <= $NAME_MAX) $"name-safe: ($safe) is over ($NAME_MAX) characters"
    $safe
}

# The nonce keeps two jobs of one repo started in the same second apart.
export def job-id [slug: string, time: datetime, nonce: string]: nothing -> string {
    assert equal (name-safe $slug) $slug "job-id: the slug is not name-safe's"
    assert ($nonce =~ '^[0-9a-f]+$') $"job-id: the nonce ($nonce) is no hex"
    let id = $"($slug)-($time | format date $STAMP_FORMAT)-($nonce)"
    assert (job-id-valid $id) $"job-id: the target refuses ($id)"
    assert ($id =~ $'-\d{($RUN_DATE_DIGITS)}-\d{6}-[0-9a-f]+$') $"job-id: units-active would not find ($id)"
    $id
}

export def job-id-valid [job: string]: nothing -> bool {
    $job =~ $JOB_ID and not ($job | str contains "..")
}

export def ref-source [job: string]: nothing -> string {
    assert (job-id-valid $job) $"ref-source: ($job | to nuon) is no job id"
    $"($REF_PREFIX)/($job)/source"
}

export def ref-result [job: string]: nothing -> string {
    assert (job-id-valid $job) $"ref-result: ($job | to nuon) is no job id"
    let ref = $"($REF_PREFIX)/($job)/result"
    assert ($ref !~ '^refs/(heads|tags|remotes)/') $"ref-result: a fetch would force the branch or tag ($ref)"
    assert ($ref != (ref-source $job)) $"ref-result: ($ref) would replace the snapshot the job started from"
    $ref
}

export def sh-quote [arg: string]: nothing -> string {
    assert not ($arg | str contains (char nul)) $"sh-quote: sh ends ($arg | to nuon) at its NUL"
    $"'($arg | str replace --all "'" "'\\''")'"
}

# The command line ssh hands the target's login shell: every word quoted.
export def remote-command [argv: list<string>]: nothing -> string {
    assert (($argv | get --optional 0 | default "") != "") $"remote-command: ($argv | to nuon) names no command"
    $argv | each { sh-quote $in } | str join " "
}

export def forward-spec [config: record, service: string, port_local?: int]: nothing -> string {
    let port = $config.forwards | get --optional $service

    if $port == null {
        error make {msg: $"no service ($service); one of ($config.forwards | columns | str join ', ')"}
    }

    assert ($port in 1..$PORT_MAX) $"forward-spec: ($service) listens on ($port), no tcp port"
    $"($LOOPBACK):($port_local | default $port):($LOOPBACK):($port)"
}

# A request the target acts on, checked whole: names as name-safe makes them, a job id, a full commit id.
export def request-valid [request: record]: nothing -> bool {
    let names = [$request.client? $request.slug?] | all {|n| ($n | describe) == string and (name-safe $n) == $n }
    let command = $request.command? | default []

    ($names and (job-id-valid ($request.job? | default "")) and $request.kind? in $KINDS
        and ($request.commit? | default "") =~ $COMMIT and ($command | describe) =~ '^list'
        and ($command | all { ($in | describe) == string })
        and (($request.kind == $KIND_AGENT) or ($command | is-not-empty)))
}

def config-load []: nothing -> record {
    let file = xdg config ...$CONFIG
    if not ($file | path exists) { die $"no ($file): this machine has no offload role \(platform fact offload\)" }
    let config = open $file
    if $config.role? not-in $OFFLOAD_ROLES { die $"($file): role is not one of ($OFFLOAD_ROLES | str join ', ')" }
    # the module's link verb writes it whole
    let missing = [host port knock forwards] | where $it not-in $config
    assert ($missing | is-empty) $"config-load: ($file) lacks ($missing)"
    assert ($config.role != $OFFLOAD_ROLE_CLIENT or $config.host != null) $"config-load: ($file) names no target"
    assert not ($config.host | default "" | str starts-with "-") $"config-load: ssh would read ($config.host) as an option"

    $config
}

def repo-top []: nothing -> path {
    let top = do { ^git rev-parse --show-toplevel } | complete
    if $top.exit_code != 0 { die "not inside a git repo; offload sends the repo's state" }
    if (do { ^git rev-parse --verify --quiet HEAD } | complete).exit_code != 0 { die "the repo has no commit yet" }
    let root = $top.stdout | str trim
    assert ($root | str starts-with "/") $"repo-top: git answered ($root | to nuon)"
    $root
}

# HEAD plus the working tree as one commit, through a scratch index; untracked files only with all, ignored never.
def snapshot-create [top: path, all: bool]: nothing -> string {
    let dir = mktemp --directory --tmpdir offload-XXXXXX
    let index = ^git -C $top rev-parse --path-format=absolute --git-path index | str trim
    let scratch = $dir | path join index
    assert ($index | str starts-with "/") $"snapshot-create: ($index) depends on the working directory"
    assert ($scratch != $index) $"snapshot-create: the user's own index ($index) would be staged into"
    # a missing one falls back to the user's git config
    let identity = [AUTHOR COMMITTER] | each {|who| [$"GIT_($who)_NAME" $"GIT_($who)_EMAIL"] } | flatten
    assert equal ($SNAPSHOT_IDENTITY | columns) $identity "snapshot-create: the snapshot's identity is not whole"

    if ($index | path exists) { cp $index $scratch }

    let tree = try {
        with-env {GIT_INDEX_FILE: $scratch} {
            if not ($scratch | path exists) { ^git -C $top read-tree HEAD }
            ^git -C $top add (if $all { "--all" } else { "--update" })
            ^git -C $top write-tree | str trim
        }
    } catch {|e| rm --recursive $dir; error make {msg: $"offload: no snapshot: ($e.msg)"} }

    rm --recursive $dir
    assert ($tree =~ $COMMIT) $"snapshot-create: write-tree gave ($tree | to nuon)"

    let commit = with-env $SNAPSHOT_IDENTITY {
        ^git -C $top commit-tree --no-gpg-sign -p HEAD -m $SNAPSHOT_MESSAGE $tree | str trim
    }

    if not ($commit =~ $COMMIT) { error make {msg: $"offload: commit-tree gave '($commit)'"} }

    $commit
}

def self-argv []: nothing -> list<string> {
    # a unit starts it in the job's worktree
    assert ($env.CURRENT_FILE | str starts-with "/") $"self-argv: ($env.CURRENT_FILE) depends on the working directory"
    assert equal ($env.CURRENT_FILE | path expand | path basename) offload.nu "self-argv: the unit would run another script"
    [$nu.current-exe --no-config-file --stdin $env.CURRENT_FILE]
}

def ssh-base [config: record]: nothing -> list<string> {
    assert ($config.port in 1..$PORT_MAX) $"ssh-base: ($config.port) is no tcp port"
    assert ($CONTROL_PERSIST_S > 0) "ssh-base: ssh takes 0 as a shared connection that never closes"
    assert ($SERVER_ALIVE_S > 0) "ssh-base: ssh takes 0 as no keepalive, and a lost target would hang"
    let identities = [($REPO | path join configs secrets keys ssh private.asc) ($nu.home-dir | path join .ssh id_ed25519_sk)]
        | where { secret-is-plaintext $in }
    let only = if ($identities | is-empty) { [] } else { [-o IdentitiesOnly=yes] }

    [
        -p ($config.port | into string) -o ControlMaster=auto -o $"ControlPath=(xdg runtime offload-%C)"
        -o $"ControlPersist=($CONTROL_PERSIST_S)" -o $"ServerAliveInterval=($SERVER_ALIVE_S)"
        ...($identities | each { [-i $in] } | flatten) ...$only
    ]
}

def master-alive [config: record]: nothing -> bool {
    assert equal $config.role $OFFLOAD_ROLE_CLIENT "master-alive: the target has no connection to itself"
    (do { ^ssh ...(ssh-base $config) -O check $config.host } | complete).exit_code == 0
}

# Reachable, or woken via the router's wol-pc; the first ssh after this opens the shared connection in the knock window.
def connect [config: record]: nothing -> nothing {
    if $config.role == $OFFLOAD_ROLE_TARGET or (master-alive $config) or (knock-open $config $PROBE_TRIES) { return }
    print --stderr $"offload: waking ($config.host) ..."
    host-wake $config
}

# The command line of `offload host <verb> ...args` on the target: this script itself there, ssh from a client.
def host-argv [config: record, verb: string, args: list<string>, --tty]: nothing -> list<string> {
    assert ($verb in $HOST_VERBS) $"host-argv: offload host has no verb ($verb)"
    assert ($config.role in $OFFLOAD_ROLES) $"host-argv: ($config.role) is neither client nor target"
    assert (not $tty or $verb in $HOST_VERBS_TERMINAL) $"host-argv: a tty would garble ($verb)'s nuon"
    assert not ($args | any { str starts-with "-" }) $"host-argv: ($verb) would read a flag in ($args)"
    assert ($verb not-in $HOST_VERBS_JOB or (job-id-valid $args.0)) $"host-argv: ($verb) takes a job, not ($args)"
    assert not ($TARGET_COMMAND | str starts-with "~") $"host-argv: quoted, no shell expands ($TARGET_COMMAND)"
    let argv = [host $verb ...$args]
    if $config.role == $OFFLOAD_ROLE_TARGET { return [...(self-argv) ...$argv] }
    let tty = if $tty { [-t] } else { [] }
    [ssh ...(ssh-base $config) ...$tty $config.host (remote-command [$TARGET_COMMAND ...$argv])]
}

# `offload host <verb> ...args` on the target with input as nuon on stdin; its stdout parsed as nuon.
def host-call [config: record, verb: string, args: list<string>, input: any = null]: nothing -> any {
    assert ($verb not-in $HOST_VERBS_TERMINAL) $"host-call: ($verb) answers no nuon"
    assert ($input == null or $verb in $HOST_VERBS_INPUT) $"host-call: ($verb) reads no input"
    let argv = host-argv $config $verb $args
    let run = $input | to nuon | do { ^($argv | first) ...($argv | skip 1) } | complete

    if $run.exit_code != 0 {
        print --stderr --no-newline $run.stderr
        exit $run.exit_code
    }

    $run.stdout | from nuon
}

# The same, handing the terminal over (attach, agent).
def host-exec [config: record, verb: string, args: list<string>, --tty]: nothing -> nothing {
    assert ($verb in $HOST_VERBS_TERMINAL) $"host-exec: ($verb)'s nuon would end up on the terminal"
    assert ($verb != agent or $tty) "host-exec: herdr needs the terminal ssh gives only with -t"
    let argv = host-argv $config $verb $args --tty=$tty
    exec ($argv | first) ...($argv | skip 1)
}

# The url and env git uses for the target's bare repo: a local path on the target, else ssh over the shared connection.
def git-remote [config: record, bare: string]: nothing -> record<url: string, env: record> {
    if not ($bare =~ $TARGET_PATH) { die $"the target reported the repo path '($bare)'" }
    if $config.role == $OFFLOAD_ROLE_TARGET { return {url: $bare, env: {}} }
    {url: $"($config.host):($bare)", env: {GIT_SSH_COMMAND: (remote-command [ssh ...(ssh-base $config)]), GIT_SSH_VARIANT: ssh}}
}

def job-arg [job: string]: nothing -> string {
    if not (job-id-valid $job) { die --misuse $"'($job)' is no job id \(offload ls\)" }
    $job
}

# Snapshot, wake, push and start: the job's record as the target wrote it.
def job-send [config: record, kind: string, untracked: bool, command: list<string>]: nothing -> record {
    assert ($kind in $KINDS) $"job-send: the target knows no kind ($kind)"
    assert equal ($command | is-empty) ($kind == $KIND_AGENT) $"job-send: a ($kind) with the command ($command)"
    let top = repo-top
    let slug = name-safe ($top | path basename)
    let client = name-safe (sys host | get hostname)
    let commit = snapshot-create $top $untracked

    connect $config
    let job = job-id $slug (date now) (random binary $NONCE_BYTES | encode hex --lower)
    let request = {job: $job, client: $client, slug: $slug, kind: $kind, commit: $commit, command: $command}
    assert (request-valid $request) $"job-send: the target would refuse ($request | to nuon)"

    let bare = (host-call $config init [$client $slug]).bare
    let remote = git-remote $config $bare
    with-env $remote.env { ^git -C $top push --no-verify --quiet $remote.url $"($commit):(ref-source $job)" }
    let started = host-call $config start [] $request
    if $started.job? != $job {
        error make {msg: $"offload: the target answered for ($job) with the job ($started.job?)"}
    }
    if $started.note? != null { print --stderr $"offload: ($started.note)" }

    $started
}

def offload-dir [...parts: string]: nothing -> path {
    assert ($parts.0 in $DIRS) $"offload-dir: offload keeps no ($parts.0)"
    # jobs-prune removes what this names
    assert ("" not-in $parts) $"offload-dir: ($parts | to nuon) names the dir above"
    let dir = xdg state offload ...$parts
    assert ($dir | str starts-with "/") $"offload-dir: XDG_STATE_HOME makes it ($dir), no absolute path"
    $dir
}

def bare-path [client: string, slug: string]: nothing -> path {
    assert equal (name-safe $client) $client "bare-path: the client's name is not name-safe's"
    assert equal (name-safe $slug) $slug "bare-path: the repo's name is not name-safe's"
    offload-dir repos $client $"($slug).git"
}

def worktree-path [client: string, slug: string, kind: string]: nothing -> path {
    assert ($kind in $KINDS) $"worktree-path: no kind ($kind)"
    assert equal (name-safe $client) $client "worktree-path: the client's name is not name-safe's"
    assert equal (name-safe $slug) $slug "worktree-path: the repo's name is not name-safe's"
    assert ($AGENT_SUFFIX != "") "worktree-path: a run would check out over the agent's work"
    offload-dir repos $client (if $kind == $KIND_AGENT { $"($slug)($AGENT_SUFFIX)" } else { $slug })
}

def job-dir [job: string]: nothing -> path {
    let dir = offload-dir jobs (job-arg $job)
    if not ($dir | path join $JOB_FILE | path exists) { die $"no job ($job) \(offload ls\)" }
    $dir
}

def job-record [job: string]: nothing -> record {
    let record = open (job-dir $job | path join $JOB_FILE)
    assert equal $record.job $job "job-record: the job file is another job's"
    assert ($record.worktree | str starts-with "/") $"job-record: ($job)'s worktree is ($record.worktree)"
    $record
}

def jobs-list []: nothing -> table {
    let dir = offload-dir jobs
    if not ($dir | path exists) { return [] }
    let active = units-active $RUN_DATE_DIGITS

    # the worker keeps its oci jobs in the same dir; only its own gc removes them
    ls $dir | where type == dir | get name | where { $in | path join $JOB_FILE | path exists } | each {|d|
        let job = open ($d | path join $JOB_FILE)
        if $job.kind? not-in $KINDS { return null }
        let exit = file-trim ($d | path join $EXIT_FILE) null
        let cancelled = job-cancelled $d

        let state = if $job.kind == $KIND_AGENT { $KIND_AGENT } else if $job.job in $active { "running" } else if $exit != null {
            $"exit ($exit)"
        } else if $cancelled != null { "cancelled" } else { "stopped" }

        {
            job: $job.job, client: $job.client, repo: $job.slug, state: $state, reason: $cancelled, started: $job.started
            worktree: $job.worktree
        }
    } | sort-by started
}

# The worktree forced to commit, untracked files gone, ignored build output kept; keep_dirty leaves a changed one alone.
def worktree-checkout [bare: path, worktree: path, commit: string, keep_dirty: bool]: nothing -> any {
    assert ($commit =~ $COMMIT) $"worktree-checkout: ($commit) is no full commit id"
    assert ($bare | path exists) $"worktree-checkout: no repo at ($bare)"
    assert ($worktree != $bare) $"worktree-checkout: ($bare) would be checked out over itself"
    # the clean below removes every untracked file there
    assert ($worktree | str starts-with $"(offload-dir repos)/") $"worktree-checkout: ($worktree) is not offload's"
    if not ($worktree | path exists) {
        ^git --git-dir $bare worktree prune
        ^git --git-dir $bare worktree add --quiet --detach --force $worktree $commit
        return null
    }

    if $keep_dirty and (^git -C $worktree status --porcelain | str trim | is-not-empty) {
        return $"kept ($worktree) as it is: it has changes, the snapshot was not checked out"
    }

    ^git -C $worktree checkout --quiet --force --detach $commit
    ^git -C $worktree clean -d --force --quiet

    null
}

def jobs-prune []: nothing -> nothing {
    assert ($JOBS_KEPT > 0) "jobs-prune: the job that just started would go"
    let active = units-active $RUN_DATE_DIGITS
    let done = jobs-list | where job not-in $active

    if ($done | length) <= $JOBS_KEPT { return }
    assert equal $done.started ($done.started | sort) "jobs-prune: the first jobs are not the oldest"

    $done | first (($done | length) - $JOBS_KEPT) | each {|j|
        let bare = bare-path $j.client $j.repo

        if ($bare | path exists) {
            for ref in [(ref-source $j.job) (ref-result $j.job)] { do { ^git --git-dir $bare update-ref -d $ref } | complete | ignore }
        }

        rm --recursive --force (offload-dir jobs $j.job)
    } | ignore
}

def herdr-server-ensure []: nothing -> nothing {
    # seq counts down below its start
    assert ($HERDR_POLLS >= 1) $"herdr-server-ensure: ($HERDR_POLLS) polls"
    assert ($HERDR_POLL_INTERVAL > 0sec) "herdr-server-ensure: the polls would spin"
    let running = { (do { ^herdr status server } | complete | get stdout) =~ "status: running" }
    if (do $running) { return }
    ^setsid -f herdr server out+err> /dev/null
    if not (seq 1 $HERDR_POLLS | any {|_| sleep $HERDR_POLL_INTERVAL; do $running }) { die "the herdr server did not start" }
}

def "main host init" [client: string, slug: string]: nothing -> nothing {
    if (name-safe $client) != $client or (name-safe $slug) != $slug { die --misuse "init: not a client and repo name" }
    let bare = bare-path $client $slug

    if not ($bare | path exists) {
        mkdir ($bare | path dirname)
        ^git init --quiet --bare $bare
    }

    print ({bare: $bare} | to nuon)
}

# Checks the job's commit out and, for a run, starts its unit; the request comes as nuon on stdin.
def "main host start" []: string -> nothing {
    let request = try { $in | from nuon } catch { die --misuse "start: stdin is no nuon" }
    if ($request | describe) !~ '^record' or not (request-valid $request) { die --misuse "start: not a valid request" }
    let bare = bare-path $request.client $request.slug
    if not ($bare | path exists) { die $"no ($bare): init first" }
    # the worker's admission, as for every client: idle desktop, then the device's consent (this desktop needs none)
    let device = $request.client | str replace --all --regex '[._]+' '-'
    assert ($device =~ $DEVICE) $"host start: no trust or answer file is named ($device)"
    assert ($SLICE | str ends-with ".slice") $"host start: ($SLICE) is no slice, a run would escape the cap"
    let local = $request.client == (name-safe (sys host | get hostname)) and $env.SSH_CONNECTION? == null
    let refused = admit $device $request.kind $local
    if $refused != null { die $"refused: ($refused)" }
    let dir = offload-dir jobs $request.job
    if ($dir | path exists) { die $"job ($request.job) exists already" }
    let worktree = worktree-path $request.client $request.slug $request.kind

    if $request.kind == $KIND_RUN {
        let busy = jobs-list | where state == running and worktree == $worktree
        if ($busy | is-not-empty) { die $"($busy.0.job) still runs in ($worktree): offload attach or stop it" }
    }

    let note = worktree-checkout $bare $worktree $request.commit ($request.kind == $KIND_AGENT)
    mkdir $dir
    $request | insert worktree $worktree | insert started (date now) | to nuon | save ($dir | path join $JOB_FILE)

    if $request.kind == $KIND_RUN {
        let log = $dir | path join $LOG_FILE
        touch $log

        (^systemd-run --user --quiet --collect $"--unit=(unit-name $request.job)" $"--description=offload ($request.job)"
            $"--slice=($SLICE)" $"--property=Nice=($NICE)" $"--property=IOWeight=($IO_WEIGHT)"
            $"--working-directory=($worktree)" $"--property=StandardOutput=append:($log)"
            $"--property=StandardError=append:($log)"
            systemd-inhibit --what=sleep --mode=block --who=offload $"--why=job ($request.job)"
            ...(self-argv) host exec $request.job)
    }

    jobs-prune

    print ({job: $request.job, worktree: $worktree, note: $note} | to nuon)
}

# The unit's command: runs the job's argv as it is, no shell, and records its exit code.
def "main host exec" [job: string]: nothing -> nothing {
    let dir = job-dir $job
    let record = job-record $job
    let command = $record.command
    assert equal $record.kind $KIND_RUN $"host exec: ($job) has no command to run"
    assert ($command | is-not-empty) $"host exec: ($job)'s command is empty"
    assert not ($dir | path join $EXIT_FILE | path exists) $"host exec: ($job) ended already"
    assert equal ($env.PWD | path expand) ($record.worktree | path expand) $"host exec: ($job) runs outside its worktree"
    let name = $command | first

    let code = if not ($name | str contains "/") and (which $name | is-empty) {
        print --stderr $"offload: ($name): command not found"
        $EXIT_NOT_FOUND
    } else {
        try { run-external $name ...($command | skip 1); 0 } catch { [$env.LAST_EXIT_CODE 1] | math max }
    }

    $code | into string | save --force ($dir | path join $EXIT_FILE)
    metrics-finished $job $KIND_RUN $code $record.started (date now) (peak-mib)

    exit $code
}

# Streams the log from its start until the job ends, then exits with the job's code.
def "main host attach" [job: string]: nothing -> nothing {
    let dir = job-dir $job
    let log = $dir | path join $LOG_FILE

    if not ($log | path exists) { die $"($job) is an agent session: offload agent" }
    let shown = do { ^systemctl --user show --property=MainPID --value (unit-name $job) } | complete | get stdout | str trim
    let pid = if $shown =~ '^\d+$' { $shown | into int } else { 0 }
    if $pid > 0 { ^tail --lines=+1 --follow $"--pid=($pid)" $log } else { ^cat $log }
    let code = file-trim ($dir | path join $EXIT_FILE) null

    if $code == null {
        let cancelled = job-cancelled $dir
        print --stderr (if $cancelled == null { $"offload: ($job) was stopped" } else { $"offload: ($job) was cancelled: ($cancelled)" })
        exit 1
    }

    print --stderr $"offload: ($job) exited ($code)"

    exit ($code | into int)
}

def "main host ls" []: nothing -> nothing { print (jobs-list | to nuon) }

def "main host stop" [job: string]: nothing -> nothing {
    job-cancel (job-dir $job) "stopped by offload stop"
    metrics-update
    print (null | to nuon)
}

# The job's worktree committed on its HEAD as the result ref; a run's shared worktree must still be at the job's commit.
def "main host snapshot" [job: string]: nothing -> nothing {
    let record = job-record $job
    assert ($record.commit =~ $COMMIT) $"host snapshot: HEAD never equals ($record.commit)"
    let head = ^git -C $record.worktree rev-parse HEAD | str trim

    if $record.kind == $KIND_RUN and $head != $record.commit { die $"($record.worktree) moved on to a later job; ($job)'s result is gone" }
    let commit = snapshot-create $record.worktree true
    ^git -C $record.worktree update-ref (ref-result $job) $commit

    print ({ref: (ref-result $job), commit: $commit, bare: (bare-path $record.client $record.slug)} | to nuon)
}

# The listed paths of the job's worktree as a tar stream on stdout; each must stay inside the worktree.
def "main host tar" [job: string]: string -> nothing {
    let paths = $in | from nuon
    let worktree = job-record $job | get worktree
    let root = $worktree | path expand
    assert not ($root | str ends-with "/") $"host tar: no path starts with ($root)/"

    for p in $paths {
        let full = $worktree | path join $p
        if not (path-inside-valid $p) or not ($full | path exists) or not ($full | path expand | str starts-with $"($root)/") {
            die $"tar: ($p) is no path inside the job's worktree"
        }
    }

    ^tar --create --directory $worktree -- ...$paths
}

def "main host agent" [job: string]: nothing -> nothing {
    let record = job-record $job
    if $record.kind != $KIND_AGENT { die $"($job) is a run: offload attach" }
    assert not ($HERDR_OPEN | str starts-with "/") $"host agent: ($HERDR_OPEN) drops the home it is joined to"
    herdr-server-ensure
    ^($nu.home-dir | path join $HERDR_OPEN) $record.worktree $"offload-($record.client)-($record.slug)"

    exec herdr
}

def "main host" []: nothing -> nothing { die --misuse "host verbs are the target's half, called by offload" }

def "main attach" [job: string]: nothing -> nothing {
    let config = config-load
    let job = job-arg $job
    connect $config
    host-exec $config attach [$job]
}

def "main stop" [job: string]: nothing -> nothing {
    let config = config-load
    let job = job-arg $job
    connect $config
    host-call $config stop [$job] | ignore
}

def "main ls" []: nothing -> nothing {
    let config = config-load
    connect $config
    print (host-call $config ls [] | reject worktree)
}

# Without paths: the job's worktree as a result ref here. With paths: those files and dirs unpacked over this repo.
def "main fetch" [job: string, ...paths: string]: nothing -> nothing {
    let config = config-load
    let job = job-arg $job
    let top = repo-top
    let bad = $paths | where { not (path-inside-valid $in) }

    if ($bad | is-not-empty) { die --misuse $"not relative paths inside the repo: ($bad | str join ', ')" }
    connect $config

    if ($paths | is-not-empty) {
        let argv = host-argv $config tar [$job]
        $paths | to nuon | ^($argv | first) ...($argv | skip 1) | ^tar --extract --directory $top
        print --stderr $"offload: unpacked ($paths | str join ' ') into ($top)"
        return
    }

    let result = host-call $config snapshot [$job]
    # forced below: another ref of the target's choosing would move a branch here
    if $result.ref != (ref-result $job) {
        error make {msg: $"offload: the target answered for ($job) with the ref ($result.ref)"}
    }
    let remote = git-remote $config $result.bare
    with-env $remote.env { ^git -C $top fetch --quiet --no-tags $remote.url $"+($result.ref):($result.ref)" }

    print --stderr $"offload: fetched ($result.ref): git diff HEAD ($result.ref)"
}

# An agent session in a herdr workspace on the target, a worktree per repo; detach with herdr's key, rerun to reattach.
def "main agent" [--untracked]: nothing -> nothing {
    let config = config-load
    let started = job-send $config $KIND_AGENT $untracked []
    host-exec $config agent [$started.job] --tty
}

# A socket-activated model service of the target on this machine's loopback, until ctrl-c.
def "main forward" [service: string, --port: int]: nothing -> nothing {
    let config = config-load
    let spec = try { forward-spec $config $service $port } catch {|e| die --misuse $e.msg }

    if $config.role == $OFFLOAD_ROLE_TARGET {
        die $"($service) is local here: http://($LOOPBACK):($config.forwards | get $service)"
    }

    let ends = $spec | split row ":"
    assert equal ($ends | length) 4 $"main forward: ($spec) is not host:port:host:port"
    assert equal [$ends.0 $ends.2] [$LOOPBACK $LOOPBACK] $"main forward: ($spec) leaves the loopback"
    let local = $ends.1

    # this machine's own llm group listens on the same port (ollama.socket): ssh would only warn and forward nothing
    if (^ss -Hltn $"sport = :($local)" | str trim) != "" {
        die $"($LOOPBACK):($local) is taken here, by the local ($service).socket or another listener; pass --port"
    }

    connect $config
    print --stderr $"offload: ($service) on http://($LOOPBACK):($local) until ctrl-c"

    exec ssh ...(ssh-base $config) -o ExitOnForwardFailure=yes -N -L $spec $config.host
}

# The peer's state without waking it: on a client the target's reach and jobs, on the target the jobs and their clients.
def "main status" []: nothing -> nothing {
    let config = config-load

    let jobs = if $config.role == $OFFLOAD_ROLE_TARGET { jobs-list } else {
        let place = host-reach $config.host

        let reach = if (master-alive $config) or (knock-open $config 1) { "awake" } else {
            $place.blocker | default "asleep or off"
        }

        print {target: $config.host, network: $place.network, reach: $reach}
        if $reach != "awake" { return }

        host-call $config ls []
    }

    let running = $jobs | where state == running

    print {running: ($running | length), jobs: ($jobs | length)}
    if ($running | is-not-empty) { print ($running | reject worktree) }

    if $config.role == $OFFLOAD_ROLE_TARGET and ($jobs | is-not-empty) {
        print ($jobs | group-by client | items {|client, js| {client: $client, last: ($js | last | get started)} })
    }
}

# The worker's protocol as this user: the same entry and job spec the lab's builder uses through its forced command.
def "main worker" [device: string, command: string]: nothing -> nothing {
    if not ($OFFLOAD_WORKER | path exists) { die $"no ($OFFLOAD_WORKER): the worker runs on the offload target" }
    assert ($OFFLOAD_WORKER | str starts-with "/") $"main worker: the repo's own ($OFFLOAD_WORKER) would run"
    exec $nu.current-exe --no-config-file $OFFLOAD_WORKER local $device $command
}

# The devices allowed to offload without asking (offload-consent's Always allow), --json for the bar.
def "main trust" [--json]: nothing -> nothing {
    let devices = trust-list
    print (if $json { $devices | to json --raw } else { $devices })
}

def "main trust revoke" [device: string]: nothing -> nothing {
    try { trust-revoke $device } catch {|e| die --misuse $e.msg }
}

# Runs a command on the target in the repo's state; --untracked adds untracked files, --detach starts it and returns.
# untyped: a typed rest makes nu parse `true` or `null` as values and refuse them
def --wrapped main [...argv]: nothing -> nothing {
    if ($argv | get --optional 0 | into string) in ["-h" "--help"] {
        print $USAGE
        return
    }

    let parsed = try { args-parse $argv } catch {|e| die --misuse $"($e.msg)\n($USAGE)" }
    let config = config-load
    let started = job-send $config $KIND_RUN $parsed.untracked $parsed.command
    print --stderr $"offload: job ($started.job) in ($started.worktree)"

    if $parsed.detach {
        print $started.job
        return
    }

    host-exec $config attach [$started.job]
}
