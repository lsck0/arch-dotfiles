#!/usr/bin/env -S nu --no-config-file
# offload's worker: one protocol for every client; self-contained, labworker runs the root-owned copy, not the repo

use std/assert

export const VERBS = [offer submit status get cancel gc]
const OCI_KINDS = [static-site oci-image arch-base arch-packages]
export const KIND_RUN = "run"
export const KIND_AGENT = "agent"
export const KIND_TIMEOUT_S = {static-site: 7200, oci-image: 3600, arch-base: 10800, arch-packages: 72000}
const NETWORK_KINDS = [arch-base arch-packages]
# may ask for the persistent volume at /cache (spec key volume)
const VOLUME_KINDS = [arch-packages]
# run pacman and bubblewrap as the container's root: a writable root filesystem, HOME left alone and podman's default
# capabilities, spelled out; the container is rootless, so they reach labworker's own ids alone
const ROOT_KINDS = [arch-packages]
const ROOT_CAPS = [CHOWN DAC_OVERRIDE FOWNER FSETID KILL NET_BIND_SERVICE SETFCAP SETGID SETPCAP SETUID SYS_CHROOT]
# base/apparmor's profile for them: without it the host's tar, curl and unzip profiles confine the container's copies
const ROOT_PROFILE = "offload-job"
const SPEC_KEYS = [kind repo commit toolchain command workdir output network memoryMiB cpus timeoutS]
const SPEC_OPTIONAL = [cache volume]
const HEADER_KEYS = [image pack shallow]
const SHALLOW_MAX = 64
export const JOB_ID = '^[a-z0-9][a-z0-9._-]{0,63}$'
export const DEVICE = '^[a-z0-9][a-z0-9-]{0,39}$'
const COMMIT = '^[0-9a-f]{40}$'
const SHA256_HEX = '^[0-9a-f]{64}$'
const REPO_NAME = '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$'
# registry host (dotted, with a port, or localhost), path, optional tag, then the digest: never a tag alone
const OCI_IMAGE = ('^(?:[a-z0-9-]+(?:\.[a-z0-9-]+)+(?::\d+)?|localhost(?::\d+)?)/[a-z0-9]+(?:(?:[._]|__|-+|/)[a-z0-9]+)*'
    + '(?::[A-Za-z0-9_][A-Za-z0-9_.-]{0,127})?@sha256:[0-9a-f]{64}$')
# an image id, the digest of the image's config: what survives podman save and load, so the pin of a streamed image
const IMAGE_ID = '^sha256:[0-9a-f]{64}$'
# a local name whose digest is the image id (the lab's toolchains), the name never resolved
const LOCAL_PIN = '^localhost/[^@]+@(?<id>sha256:[0-9a-f]{64})$'
# a docker-archive's config member: <hex>.json (docker) or blobs/sha256/<hex> (podman)
const ARCHIVE_CONFIG = '^(?:blobs/sha256/)?[0-9a-f]{64}(?:\.json)?$'
const NIX_REFUSAL = ("nix toolchains are not offered: nix-daemon's builders run outside the job's unit and its cap, "
    + "and the derivation's closure is not on this machine")
const COMMAND_MAX = 256
const ARG_MAX = 4096
const ORIGINAL_MAX = 65536
# linux's MAX_ARG_STRLEN: sshd and offload hand the command over as one argument
const ARG_STRLEN_MAX = 131072
const MEMORY_MIN_MIB = 256
const HEADER_MAX = 4096
const PACK_MAX = 2147483648
const IMAGE_MAX = 8589934592
const DISK_MIN = 21474836480
const CACHE_PATHS_MAX = 16
const CACHE_KEY_MAX = 21474836480
const CACHE_TOTAL_MAX = 64424509440
const IMAGE_UNUSED = 7day
# all volumes of this user together, 150 GiB; outside CACHE_TOTAL_MAX
const VOLUME_MAX = 161061273600
const VOLUME_UNUSED = 60day
const RUNNING_MAX = 1

const SELF = path self
export const GATE_DIR = "/run/offload/gate"
export const CONSENT_DIR = "/run/offload/consent"
export const ANSWER_DIR = "/run/offload/answers"
const METRICS_DIR = "/run/offload/metrics"
export const TRUST_DIR = "/var/lib/offload/trust"
# {memoryMiB, cpus}: the module's caps, written by its system verb
const LIMITS = "/etc/offload/limits.nuon"
const POWER = "/sys/class/power_supply"
export const SLICE = "offload.slice"
export const UNIT_PREFIX = "offload-"
# a job id's stamp date digits: the worker's jobs YYYYMMDD, offload host start's runs MMDD
export const JOB_DATE_DIGITS = 8
export const RUN_DATE_DIGITS = 4
# under offload-enforce.service's TimeoutStartSec, so a wedged stop is reported, not killed with the service
const STOP_WAIT = 45sec
const ENFORCE_TIMEOUT = 1min
export const NICE = 10
const TASKS_MAX = 4096
export const IO_WEIGHT = 10
# past the job's own timeout podman already killed it; this only catches a wedged runner
const RUNTIME_MARGIN_S = 600
export const CONSENT_WAIT = 60sec
export const CONSENT_WINDOW = 15min
const CONSENT_POLL = 1sec
const GC_AGE = 24hr
const STAMP_FORMAT = "%Y%m%d-%H%M%S"
const NONCE_BYTES = 2

export const JOB_FILE = "job.nuon"
export const EXIT_FILE = "exit"
const CANCEL_FILE = "cancelled"
export const LOG_FILE = "log"
const PACK_FILE = "source.pack"
const START_LOCK = "start.lock"
const IMAGE_FILE = "image.tar"
const ERROR_FILE = "error"
const CACHE_TREE = "tree"
const CACHE_USED = "used"
const VOLUME_MOUNT = "/cache"
const SOURCE_DIR = "src"
const ARTIFACT = "artifact.tar.zst"
const MANIFEST = "manifest.json"
const RESULT = "result.tar"
const SANDBOX = "/src"

def fail [msg: string] {
    assert ($msg != "") "fail: says nothing"
    error make {msg: $msg}
}

# A shared path of the worker; OFFLOAD_ROOT prefixes them all for the tests, never for serve, which drops it.
export def state-at [path: string]: nothing -> string {
    let root = $env.OFFLOAD_ROOT? | default ""
    assert ($root == "" or ($root | str starts-with "/")) $"state-at: OFFLOAD_ROOT is ($root), no absolute path"
    assert ($path | str starts-with "/") $"state-at: ($path) would run into the root's name"
    $root + $path
}

def is-string [value: any]: nothing -> bool { ($value | describe) == "string" }

def is-int [value: any]: nothing -> bool { ($value | describe) == "int" }

def is-record [value: any]: nothing -> bool { ($value | describe) =~ '^record' }

# A list of 1 to max items.
def is-list [value: any, max: int]: nothing -> bool {
    assert ($max > 0) $"is-list: no list holds 1 to ($max) items"
    ($value | describe) =~ '^list' and ($value | is-not-empty) and ($value | length) <= $max
}

# A file's text trimmed, null when it cannot be read.
def text-read [path: path]: nothing -> any {
    assert ($path | str starts-with "/") $"text-read: ($path) depends on the working directory"
    try { open --raw $path | str trim } catch { null }
}

# Removes a tree the container's uids own part of, inside podman's user namespace; whether it is gone.
def unshare-rm [path: path]: nothing -> bool {
    assert ($path | str starts-with "/") $"unshare-rm: ($path) depends on the working directory"
    assert (".." not-in ($path | path split)) $"unshare-rm: ($path) leaves its own tree"
    assert (($path | path split | length) > 3) $"unshare-rm: ($path) is no job's or cache entry's"
    do { ^podman unshare rm --recursive --force -- $path } | complete | ignore
    not ($path | path exists)
}

def unshare-copy [from: path, to: path]: nothing -> nothing {
    assert ($from | str starts-with "/") $"unshare-copy: from ($from) depends on the working directory"
    assert ($to | str starts-with "/") $"unshare-copy: to ($to) depends on the working directory"
    mkdir ($to | path dirname)
    ^podman unshare cp --archive --reflink=auto -- $from $to
}

# The verb and argument of an ssh original command, refused unless exactly one of VERBS with the argument it takes.
export def command-parse [original: string]: nothing -> record<verb: string, arg: string> {
    assert ($ORIGINAL_MAX < $ARG_STRLEN_MAX) $"command-parse: no command of ($ORIGINAL_MAX) bytes ever gets here"
    if ($original | str length --utf-8-bytes) > $ORIGINAL_MAX { fail "the command is too long" }
    let parsed = $original | parse --regex '(?s)^(?<verb>[a-z]+)(?: (?<arg>.*))?$' | get --optional 0

    if $parsed == null or $parsed.verb not-in $VERBS {
        fail $"not a worker command; one of ($VERBS | str join ', ')"
    }

    let arg = $parsed.arg? | default ""

    match $parsed.verb {
        "offer" | "gc" => { if $arg != "" { fail $"($parsed.verb) takes no argument" } }
        "submit" => { if $arg == "" { fail "submit takes the job as JSON" } }
        _ => { if not ($arg =~ $JOB_ID) { fail $"($parsed.verb) takes a job id" } }
    }

    {verb: $parsed.verb, arg: $arg}
}

export def path-inside-valid [path: any]: nothing -> bool {
    ((is-string $path) and $path != "" and not ($path | str starts-with "/") and not ($path | str contains (char nul))
        and ($path | split row "/" | all { $in != ".." }))
}

export def toolchain-validate [toolchain: any]: nothing -> nothing {
    if not (is-record $toolchain) { fail "toolchain is no object" }
    let keys = $toolchain | columns
    if "nix" in $keys or "drv" in $keys { fail $NIX_REFUSAL }
    if $keys != [oci] { fail "toolchain is {oci: <sha256:<id> or registry/name@sha256:<digest>>}" }

    if not (is-string $toolchain.oci) or not ($toolchain.oci =~ $IMAGE_ID or $toolchain.oci =~ $OCI_IMAGE) {
        fail "toolchain.oci is no pinned image: sha256:<64 hex image id> or registry/name[:tag]@sha256:<64 hex>"
    }
}

# A job's cache: only paths, each relative and inside the checkout, none in .git; the key is the worker's own.
def cache-validate [cache: any]: nothing -> nothing {
    if not (is-record $cache) or ($cache | columns) != [paths] { fail "cache is {paths: [...]}" }
    let paths = $cache.paths

    if not (is-list $paths $CACHE_PATHS_MAX) {
        fail $"cache.paths is a list of 1 to ($CACHE_PATHS_MAX) paths"
    }

    for p in $paths {
        if not (path-inside-valid $p) or $p == "." or ($p | split row "/" | first) == ".git" {
            fail "cache.paths holds a path that is not inside the checkout, the checkout itself or in .git"
        }
    }

    if ($paths | uniq | length) != ($paths | length) { fail "cache.paths repeats a path" }
}

# A submitted job, checked whole against limits {memoryMiB, cpus}; its first fault is the error.
export def spec-validate [spec: any, limits: record]: nothing -> record {
    assert equal ($KIND_TIMEOUT_S | columns) $OCI_KINDS "worker: a kind without its longest timeout"
    assert ($NETWORK_KINDS | all { $in in $OCI_KINDS }) $"worker: ($NETWORK_KINDS) may use the network, and one is no kind"
    assert ($SPEC_OPTIONAL | all { $in not-in $SPEC_KEYS }) $"worker: ($SPEC_OPTIONAL) are optional and required at once"
    if not (is-record $spec) { fail "the job is no JSON object" }
    let keys = $spec | columns
    let missing = $SPEC_KEYS | where $it not-in $keys
    if ($missing | is-not-empty) { fail $"the job lacks ($missing | str join ', ')" }
    let unknown = $keys | where $it not-in ($SPEC_KEYS ++ $SPEC_OPTIONAL)
    if ($unknown | is-not-empty) { fail $"the job has unknown keys ($unknown | str join ', ')" }
    if not (is-string $spec.kind) or $spec.kind not-in $OCI_KINDS { fail $"kind is one of ($OCI_KINDS | str join ', ')" }

    if not (is-string $spec.repo) or not ($spec.repo =~ $REPO_NAME) or ($spec.repo | str contains "..") {
        fail "repo is no repo name"
    }

    if not (is-string $spec.commit) or not ($spec.commit =~ $COMMIT) { fail "commit is no full 40-hex commit id" }
    toolchain-validate $spec.toolchain
    let command = $spec.command

    if not (is-list $command $COMMAND_MAX) {
        fail $"command is a list of 1 to ($COMMAND_MAX) arguments"
    }

    let bad = $command | where {|a|
        not (is-string $a) or ($a | str length --utf-8-bytes) > $ARG_MAX or ($a | str contains (char nul))
    }

    if ($bad | is-not-empty) { fail "command holds an argument that is no string, too long or with a NUL" }

    for field in [workdir output] {
        if not (path-inside-valid ($spec | get $field)) { fail $"($field) is no relative path inside the checkout" }
    }

    if ($spec.network | describe) != "bool" { fail "network is a bool" }
    if $spec.network and $spec.kind not-in $NETWORK_KINDS { fail $"only ($NETWORK_KINDS | str join ', ') may use the network" }

    if not (is-int $spec.memoryMiB) or $spec.memoryMiB < $MEMORY_MIN_MIB or $spec.memoryMiB > $limits.memoryMiB {
        fail $"memoryMiB is ($MEMORY_MIN_MIB) to ($limits.memoryMiB)"
    }

    if ($spec.cpus | describe) not-in [int float] or $spec.cpus <= 0 or $spec.cpus > $limits.cpus {
        fail $"cpus is above 0 and at most ($limits.cpus)"
    }

    let timeout_max = $KIND_TIMEOUT_S | get $spec.kind

    if not (is-int $spec.timeoutS) or $spec.timeoutS < 1 or $spec.timeoutS > $timeout_max {
        fail $"timeoutS is 1 to ($timeout_max) for ($spec.kind)"
    }

    if "cache" in $keys { cache-validate $spec.cache }

    if "volume" in $keys {
        if ($spec.volume | describe) != "bool" { fail "volume is a bool" }
        if $spec.volume and $spec.kind not-in $VOLUME_KINDS { fail $"only ($VOLUME_KINDS | str join ', ') may use a volume" }
    }

    $spec
}

# The image id a ref pins: a bare sha256:<id>, or localhost/<name>@sha256:<id>; null for a registry digest.
export def image-pin [ref: string]: nothing -> any {
    if $ref =~ $IMAGE_ID { return $ref }
    let pin = $ref | parse --regex $LOCAL_PIN | get --optional 0.id
    assert ($pin == null or $pin =~ $IMAGE_ID) $"image-pin: ($ref) gave ($pin), no image id"
    $pin
}

# The submit header {image?, pack, shallow?}: byte counts of what follows; a streamed image must be pinned by its id.
export def header-validate [header: any, spec: record]: nothing -> record<image: int, pack: int, shallow: list<string>> {
    if not (is-record $header) { fail "the header is no JSON object" }
    let unknown = $header | columns | where $it not-in $HEADER_KEYS
    if ($unknown | is-not-empty) { fail $"the header has unknown keys ($unknown | str join ', ')" }
    let pack = $header.pack?
    if not (is-int $pack) or $pack < 1 or $pack > $PACK_MAX { fail $"header.pack is 1 to ($PACK_MAX) bytes" }
    let image = $header.image? | default 0
    if not (is-int $image) or $image < 0 or $image > $IMAGE_MAX { fail $"header.image is 0 to ($IMAGE_MAX) bytes" }

    if $image > 0 and (image-pin $spec.toolchain.oci) == null {
        fail "a streamed image is pinned by its image id: toolchain.oci is sha256:<id> or localhost/<name>@sha256:<id>"
    }

    let shallow = $header.shallow? | default []
    let ids = ($shallow | describe) =~ '^list' and ($shallow | all { (is-string $in) and ($in =~ $COMMIT) })

    if not $ids or ($shallow | length) > $SHALLOW_MAX or ($shallow | uniq | length) != ($shallow | length) {
        fail $"header.shallow is a list of at most ($SHALLOW_MAX) distinct 40-hex commit ids"
    }

    {image: $image, pack: $pack, shallow: $shallow}
}

# The cache entries to evict, least recently used first, so the rest plus incoming bytes fit max; keep is never evicted.
export def cache-evict [entries: list<record>, max: int, incoming: int, keep: any]: nothing -> list<string> {
    assert ($max > 0) $"cache-evict: a cache of at most ($max) bytes holds nothing"
    assert ($incoming >= 0) $"cache-evict: ($incoming) bytes come in"
    assert equal ($entries | each { $in.key } | uniq --repeated) [] "cache-evict: an entry counts twice"
    let rest = $entries | where key != $keep | sort-by used
    let total = $rest | reduce --fold $incoming {|e, acc| $acc + $e.bytes }

    let picked = $rest | reduce --fold {total: $total, evict: []} {|e, acc|
        if $acc.total <= $max { $acc } else { {total: ($acc.total - $e.bytes), evict: ($acc.evict | append $e.key)} }
    }
    assert ($picked.total <= $max or ($picked.evict | length) == ($rest | length)) $"cache-evict: ($picked.total) bytes stay over ($max)"
    $picked.evict
}

# The worker's cache key: the device, the repo and the image id; the job never names it.
export def cache-key [device: string, repo: string, image: string]: nothing -> string {
    # a newline inside a part would let two jobs share a key
    for part in [$device $repo $image] { assert ($part !~ '\n') $"cache-key: ($part | to nuon) spans lines" }
    assert ($device != "") "cache-key: every device would share the entry"
    assert ($image | str starts-with "sha256:") $"cache-key: ($image) is a name, which may move to another image"
    [$device $repo $image] | str join "\n" | hash sha256
}

# A link target (realpath -m) inside root.
export def target-inside [root: string, target: string]: nothing -> bool {
    assert ($root | str starts-with "/") $"target-inside: the root ($root) is not absolute"
    assert not ($root | str ends-with "/") $"target-inside: nothing starts with ($root)/"
    $target == $root or ($target | str starts-with $"($root)/")
}

# Whether the machine runs on battery: a discharging battery and no mains or usb supply online. A desktop has neither.
export def power-on-battery [supplies: list<record>]: nothing -> bool {
    if ($supplies | any {|s| $s.type? in [Mains USB] and $s.online? == "1" }) { return false }
    $supplies | any {|s| $s.type? == "Battery" and $s.status? == "Discharging" }
}

# Why the desktop is not idle, empty when it is; a missing gate counts as busy, never run past a gate that is down.
export def gate-reasons [sessions: list<any>, on_battery: bool, missing: int = 0]: nothing -> list<string> {
    assert ($missing >= 0) $"gate-reasons: ($missing) gates are missing"
    let valid = $sessions | where {|s|
        (is-record $s) and ($s.gamemode? | describe) == "bool" and ($s.obs? | describe) == "bool"
    }

    [
        (if ($valid | length) != ($sessions | length) { "a login's gate state is unreadable" })
        (if $missing > 0 { "a login's idle gate is not running" })
        (if ($valid | any { $in.gamemode }) { "a game runs in gamemode" })
        (if ($valid | any { $in.obs }) { "obs is streaming or recording" })
        (if $on_battery { "the desktop is on battery" })
    ] | compact
}

# allow, deny or ask: trusted allows; else the desktop's answer while fresh and, with a nonce, for that very request.
export def consent-decide [trusted: bool, answer: any, nonce: any, now: datetime]: nothing -> string {
    assert ($nonce == null or (is-string $nonce)) $"consent-decide: no answer carries the nonce ($nonce | to nuon)"
    assert ($CONSENT_WAIT < $CONSENT_WINDOW) $"consent-decide: an answer awaited for ($CONSENT_WAIT) would be stale"
    if $trusted { return "allow" }
    if not (is-record $answer) { return "ask" }
    let time = try { $answer.time | into datetime } catch { return "ask" }
    if $now - $time > $CONSENT_WINDOW or $time > $now { return "ask" }
    if $nonce != null and $answer.nonce? != $nonce { return "ask" }

    match $answer.answer? { "once" => "allow", "deny" => "deny", _ => "ask" }
}

export def manifest-build [job: record, run: record, worker: record]: nothing -> record {
    {
        id: $job.job, kind: $job.kind, commit: $job.commit, toolchain: $job.spec.toolchain, command: $job.command
        started: ($run.started | format date "%+"), ended: ($run.ended | format date "%+"), exit: $run.exit
        peakMemoryMiB: $run.peakMiB, sha256: $run.sha256, worker: $worker
    }
}

# The worker's metrics state: its running jobs and each kind's last finished job, finished one replacing its kind's.
export def metrics-state [previous: any, running: int, finished: any]: nothing -> record {
    assert ($running >= 0) $"metrics-state: ($running) jobs run"
    assert ($finished == null or $finished.kind in [...$OCI_KINDS $KIND_RUN]) $"metrics-state: no kind ($finished.kind?)"
    let last = if (is-record $previous) and (is-record $previous.last?) { $previous.last } else { {} }

    let last = if $finished == null { $last } else {
        $last | upsert $finished.kind ($finished | reject kind)
    }

    {running: $running, last: $last}
}

export def offer-build [reasons: list<string>, running: int, free_mib: int, limits: record, images: list<string>]: nothing -> record {
    assert ($RUNNING_MAX > 0) "offer-build: an idle worker would be busy"
    assert ($running >= 0) $"offer-build: ($running) jobs run"
    assert ($free_mib >= 0) $"offer-build: ($free_mib) MiB are free"
    assert ("" not-in $reasons) "offer-build: a refusal without its reason"
    let reason = if ($reasons | is-not-empty) { $reasons | str join "; " } else if $running >= $RUNNING_MAX {
        "a job is running"
    }

    {
        accepts: ($reason == null), reason: $reason, freeMemoryMiB: $free_mib, images: $images
        cap: {
            memoryMiB: $limits.memoryMiB, cpus: $limits.cpus, kinds: $OCI_KINDS, toolchains: [oci]
            timeoutS: $KIND_TIMEOUT_S, imageBytes: $IMAGE_MAX, packBytes: $PACK_MAX
            cacheBytes: $CACHE_KEY_MAX, volumeBytes: $VOLUME_MAX
        }
    }
}

export def job-id [device: string, time: datetime, nonce: string]: nothing -> string {
    assert ($device =~ $DEVICE) $"job-id: ($device) is no device name"
    assert ($nonce =~ '^[0-9a-f]+$') $"job-id: the nonce ($nonce) is no hex"
    let id = $"($device)-($time | format date $STAMP_FORMAT)-($nonce)"
    assert ($id =~ $JOB_ID) $"job-id: no verb takes ($id)"
    assert ($id =~ $'-\d{($JOB_DATE_DIGITS)}-\d{6}-[0-9a-f]+$') $"job-id: units-active would not find ($id)"
    $id
}

export def save-atomic [path: path]: string -> nothing {
    let text = $in
    assert ($text != "") $"save-atomic: ($path) would be emptied"
    assert (($path | path type) != dir) $"save-atomic: mv would put the file into the dir ($path)"
    assert ($path | str starts-with "/") $"save-atomic: ($path) depends on the working directory"
    let tmp = ^mktemp --tmpdir=($path | path dirname) $".($path | path basename).XXXXXX" | str trim

    try {
        $text | save --force $tmp
        ^chmod 644 $tmp
        ^mv --force $tmp $path
    } catch {|e|
        rm --force $tmp
        fail $e.msg
    }
}

def uid []: nothing -> string { ^id -u | str trim }

# The caller's user manager; pam_systemd sets both for an ssh session, the uid's runtime dir stands in elsewhere.
def manager-env []: nothing -> record {
    let runtime = $env.XDG_RUNTIME_DIR? | default $"/run/user/(uid)"
    assert ($runtime | str starts-with "/") $"manager-env: XDG_RUNTIME_DIR is ($runtime), no absolute path"
    {XDG_RUNTIME_DIR: $runtime, DBUS_SESSION_BUS_ADDRESS: $"unix:path=($runtime)/bus"}
}

def jobs-dir []: nothing -> path {
    let state = $env.XDG_STATE_HOME? | default ($nu.home-dir | path join .local state)
    assert ($state | str starts-with "/") $"jobs-dir: XDG_STATE_HOME is ($state), no absolute path"
    $state | path join offload jobs
}

export def unit-name [id: string]: nothing -> string {
    assert ($id != "") "unit-name: a job without an id"
    assert not ($id | str ends-with ".service") $"unit-name: ($id) is a unit already"
    $"($UNIT_PREFIX)($id).service"
}

# Active unit ids whose job id stamp has this many date digits: the worker's (YYYYMMDD) by default, offload's (MMDD) 4.
export def units-active [date_digits: int = $JOB_DATE_DIGITS]: nothing -> list<string> {
    # it stands in systemctl's glob and in the regex that strips it
    assert ($UNIT_PREFIX =~ '^[a-z-]+$') $"units-active: ($UNIT_PREFIX) reads as a pattern"
    assert ($date_digits in [$JOB_DATE_DIGITS $RUN_DATE_DIGITS]) $"units-active: no job id has ($date_digits) date digits"
    assert ($JOB_DATE_DIGITS != $RUN_DATE_DIGITS) "units-active: the worker's jobs and offload's runs look alike"
    with-env (manager-env) {
        ^systemctl --user list-units $"($UNIT_PREFIX)*" --type=service --state=active,activating --plain --no-legend
    } | lines | each { split row " " | first | str replace --regex $'^($UNIT_PREFIX)' '' | str replace --regex '\.service$' '' }
    | where $it =~ $'-\d{($date_digits)}-\d{6}-[0-9a-f]+$'
}

def limits-load []: nothing -> record {
    let limits = try { open (state-at $LIMITS) } catch { fail "the worker is not set up here (no /etc/offload/limits.nuon)" }
    if not (is-int $limits.memoryMiB?) or ($limits.cpus? | describe) not-in [int float] { fail $"($LIMITS) is malformed" }
    $limits
}

def gate-sessions []: nothing -> list<any> {
    let dir = state-at $GATE_DIR
    assert ($dir !~ '[*?{\[]') $"gate-sessions: ($dir) reads as a pattern in the glob"
    if not ($dir | path exists) { return [] }
    glob $"($dir)/*.json" | each {|f| try { open $f } catch { null } }
}

def power-supplies []: nothing -> list<record> {
    glob $"(state-at $POWER)/*" | each {|d|
        {type: (text-read ($d | path join type)), online: (text-read ($d | path join online)), status: (text-read ($d | path join status))}
    }
}

# the offload group's logins with a running manager: each one owes a gate file
def gate-missing []: nothing -> int {
    let members = try { open --raw (state-at /etc/group) } catch { "" } | lines | parse "{name}:{x}:{gid}:{users}"
    | where name == offload | get --optional 0.users | default "" | split row "," | where $it != ""

    $members | each {|user| try { ^id -u $user | str trim } catch { null } } | compact
    | where {|uid| (state-at $"/run/user/($uid)" | path exists) and not (state-at $"($GATE_DIR)/($uid).json" | path exists) }
    | length
}

def gate-now []: nothing -> list<string> {
    gate-reasons (gate-sessions) (power-on-battery (power-supplies)) (gate-missing)
}

def free-memory-mib []: nothing -> int {
    open /proc/meminfo | lines | parse --regex '^MemAvailable:\s+(?<kb>\d+) kB' | get --optional 0.kb | default 0
    | into int | $in // 1024
}

def answer-read [device: string]: nothing -> any {
    assert ($device =~ $DEVICE) $"answer-read: ($device) is no device name"
    try { open (state-at $ANSWER_DIR | path join $"($device).nuon") } catch { null }
}

# allow or deny: the desktop's answer to the request with nonce, awaited for CONSENT_WAIT; null when none came.
def consent-await [device: string, nonce: string]: nothing -> any {
    assert ($nonce != "") "consent-await: any answer for the device would do"
    assert ($CONSENT_POLL < $CONSENT_WAIT) $"consent-await: a poll of ($CONSENT_POLL) misses the wait"
    let deadline = (date now) + $CONSENT_WAIT

    while (date now) < $deadline {
        sleep $CONSENT_POLL
        let decided = consent-decide false (answer-read $device) $nonce (date now)
        if $decided != "ask" { return $decided }
    }

    null
}

# Null when the device may go on, else why not; a nonce in the request name, else another group member could squat it.
def consent [device: string, verb: string, local: bool]: nothing -> any {
    if $local { return null }
    assert ($device =~ $DEVICE) $"consent: ($device) is no device name"
    assert ($verb =~ '^[a-z]+$') $"consent: the desktop would be asked about '($verb)'"
    let denied = $"($device) was denied on this desktop"
    let trusted = state-at $TRUST_DIR | path join $"($device).nuon" | path exists
    let decided = consent-decide $trusted (answer-read $device) null (date now)
    if $decided == "allow" { return null }
    if $decided == "deny" { return $denied }
    let dir = state-at $CONSENT_DIR
    if not ($dir | path exists) { return "the desktop cannot ask for consent here" }
    let nonce = random binary 8 | encode hex --lower
    let request = {device: $device, verb: $verb, user: (^id -un | str trim), nonce: $nonce, time: (date now)}
    let file = $dir | path join $"($device).($nonce).nuon"
    try { $request | to nuon | save-atomic $file } catch {|e| return $"the desktop cannot ask for consent: ($e.msg)" }
    let answer = consent-await $device $nonce
    rm --force $file

    match $answer { "allow" => null, "deny" => $denied, _ => $"($device) got no answer on this desktop" }
}

# Null when a job may start now, else why not: the idle gate first, so a game is never interrupted by a question.
export def admit [device: string, verb: string, local: bool]: nothing -> any {
    let reasons = gate-now
    if ($reasons | is-not-empty) { return ($reasons | str join "; ") }
    consent $device $verb $local
}

# Refreshes this user's metrics state; finished: the job that just ended, {kind, exit, seconds, peakMiB, ended}.
export def metrics-update [finished: any = null, done: string = ""]: nothing -> nothing {
    assert equal ($finished == null) ($done == "") "metrics-update: a finished job comes with its id"
    if not (state-at $METRICS_DIR | path exists) { return }
    let file = state-at $METRICS_DIR | path join $"(uid).json"
    let previous = try { open $file } catch { null }

    try { metrics-state $previous (units-active | where $it != $done | length) $finished | to json --raw | save-atomic $file } catch {|e|
        print --stderr $"offload: metrics not saved to ($file): ($e.msg)"
    }
}

# Refreshes the metrics with job id of kind that ran from started to ended; its unit, still active, is not running.
export def metrics-finished [id: string, kind: string, exit: int, started: datetime, ended: datetime, peak: int]: nothing -> nothing {
    assert ($id =~ $JOB_ID) $"metrics-finished: ($id) is no job id"
    assert ($peak >= 0) $"metrics-finished: ($id) peaked at ($peak) MiB"
    let seconds = ($ended - $started) / 1sec | math round
    metrics-update {kind: $kind, exit: $exit, seconds: $seconds, peakMiB: $peak, ended: (($ended | into int) // 1_000_000_000)} $id
}

def job-dir [id: string]: nothing -> path {
    if not ($id =~ $JOB_ID) { fail "no job id" }
    jobs-dir | path join $id
}

# The job's record, only for the device that submitted it (local: any of the caller's own).
def job-load [id: string, device: string, local: bool]: nothing -> record {
    let file = job-dir $id | path join $JOB_FILE
    let job = try { open $file } catch { fail $"no job ($id)" }
    if not $local and $job.client? != $device { fail $"no job ($id)" }
    assert equal $job.job $id $"job-load: ($file) is another job's"
    $job
}

export def job-state [dir: path, active: list<string>]: nothing -> record {
    assert ($dir | str starts-with "/") $"job-state: ($dir) depends on the working directory"
    let id = $dir | path basename
    let cancelled = text-read ($dir | path join $CANCEL_FILE)
    let error = text-read ($dir | path join $ERROR_FILE)
    let exit = text-read ($dir | path join $EXIT_FILE)

    let state = if $cancelled != null { "cancelled" } else if $exit != null {
        if $exit == "0" and ($dir | path join $MANIFEST | path exists) { "done" } else { "failed" }
    } else if $id in $active { "running" } else { "lost" }

    {id: $id, state: $state, exit: (if $exit != null { $exit | into int }), reason: ($cancelled | default $error)}
}

# Why the job was cancelled, null when it was not.
export def job-cancelled [dir: path]: nothing -> any { text-read ($dir | path join $CANCEL_FILE) }

# Stops the jobs' units, waiting at most STOP_WAIT for all of them; null when they stopped, else why not.
export def units-stop [ids: list<string>]: nothing -> any {
    if ($ids | is-empty) { return null }
    let units = $ids | each { unit-name $in }
    let wait_s = $STOP_WAIT / 1sec | into int
    assert ($wait_s > 0) "units-stop: timeout takes 0 as no limit"
    let stopped = with-env (manager-env) { do { ^timeout $wait_s systemctl --user stop ...$units } | complete }
    if $stopped.exit_code == 0 { return null }
    let why = $stopped.stderr | str trim | default --empty $"exit ($stopped.exit_code)"

    $"($units | str join ' ') not stopped within ($STOP_WAIT): ($why)"
}

# Marks the job cancelled with why; a finished job stays as it is. False when it had finished already.
def job-mark [dir: path, reason: string]: nothing -> bool {
    assert ($reason != "") $"job-mark: ($dir) cancelled without a reason"
    assert ($dir | str starts-with "/") $"job-mark: ($dir) depends on the working directory"
    if ($dir | path join $EXIT_FILE | path exists) { return false }
    $reason | save --force ($dir | path join $CANCEL_FILE)
    true
}

# Marks the job cancelled with why and stops its unit; a finished job stays as it is, a unit that does not stop fails.
export def job-cancel [dir: path, reason: string]: nothing -> nothing {
    assert (($dir | path basename) =~ $JOB_ID) $"job-cancel: ($dir) is no job's"
    if not (job-mark $dir $reason) { return }
    let failed = units-stop [($dir | path basename)]
    if $failed != null { fail $failed }
}

# The images this user's store holds: each id (sha256:...) and each registry/name@sha256 digest it is known by.
def images-held []: nothing -> list<string> {
    let got = do { ^podman images --no-trunc --format "{{.ID}}|{{.Repository}}|{{.Digest}}" } | complete
    if $got.exit_code != 0 { return [] }

    $got.stdout | lines | where $it != "" | each {|l|
        let f = $l | split row "|"
        [$f.0 (if ($f | length) == 3 and $f.1 != "<none>" and $f.2 =~ '^sha256:' { $"($f.1)@($f.2)" })]
    } | flatten | compact | uniq
}

def image-hex [id: string]: nothing -> string {
    let hex = $id | str replace --regex '^sha256:' ''
    assert ($hex =~ $SHA256_HEX) $"image-hex: ($id) is no image id"
    $hex
}

def image-exists [ref: string]: nothing -> bool {
    assert ($ref =~ '^[a-z0-9]') $"image-exists: podman would not read ($ref) as an image"
    (do { ^podman image exists $ref } | complete).exit_code == 0
}

def verb-offer [device: string, local: bool]: nothing -> record {
    let limits = limits-load
    let running = units-active | length
    let reason = admit $device offer $local
    offer-build ([$reason] | compact) $running (free-memory-mib) $limits (images-held)
}

# One line from stdin, read byte by byte so nothing past its newline is taken.
def header-read []: nothing -> any {
    # each id is 40 digits, two quotes and a comma
    assert ($HEADER_MAX > $SHALLOW_MAX * 43) $"header-read: ($SHALLOW_MAX) shallow ids do not fit ($HEADER_MAX) bytes"
    let got = do { ^bash -c $"LC_ALL=C IFS= read -r -n ($HEADER_MAX + 1) line || exit 1; printf '%s' \"$line\"" } | complete
    if $got.exit_code != 0 or ($got.stdout | str length --utf-8-bytes) > $HEADER_MAX { fail "stdin starts with no header line" }
    try { $got.stdout | from json } catch { fail "the header is no JSON" }
}

# Exactly bytes of stdin into file; head reads no further than it writes.
def stdin-take [file: path, bytes: int, what: string]: nothing -> nothing {
    assert ($bytes > 0) $"stdin-take: ($bytes) bytes of ($what)"
    assert not ($file | path exists) $"stdin-take: ($file) holds another ($what)"
    ^head --bytes=($bytes) o> $file
    if (ls $file | get 0.size | into int) != $bytes { fail $"stdin ended inside the ($what)" }
}

def verb-submit [device: string, local: bool, text: string]: nothing -> record {
    let limits = limits-load
    let reason = admit $device submit $local

    if $reason != null { fail $"refused: ($reason)" }
    let parsed = try { $text | from json } catch { fail "the job is no JSON" }
    let spec = spec-validate $parsed $limits
    if (units-active | length) >= $RUNNING_MAX { fail "refused: a job is running" }
    let jobs = jobs-dir
    mkdir $jobs
    let header = header-validate (header-read) $spec
    let pin = image-pin $spec.toolchain.oci
    assert ($header.image == 0 or $pin != null) "verb-submit: header-validate let an image through that nothing pins"

    if $header.image == 0 and $pin != null and not (image-exists (image-hex $pin)) {
        fail $"refused: image ($spec.toolchain.oci) is not on this worker; stream it"
    }

    let free = ^df --output=avail --block-size=1 $jobs | lines | last | str trim | into int
    # a volume may grow to its cap while the job runs, where nothing stops it
    let room = if ($spec.volume? | default false) { $VOLUME_MAX } else { 0 }
    if $free < $DISK_MIN + $room + $header.image + $header.pack { fail "refused: too little free disk" }
    let id = job-id $device (date now) (random binary $NONCE_BYTES | encode hex --lower)
    let dir = $jobs | path join $id
    mkdir $dir

    try {
        if $header.image > 0 { stdin-take ($dir | path join $IMAGE_FILE) $header.image "image archive" }
        stdin-take ($dir | path join $PACK_FILE) $header.pack pack
    } catch {|e|
        rm --recursive --force $dir
        fail $e.msg
    }

    let job = {
        job: $id, client: $device, slug: ($spec.repo | str replace --all --regex '[^A-Za-z0-9._-]+' '-')
        kind: $spec.kind, commit: $spec.commit, command: $spec.command, worktree: ($dir | path join $SOURCE_DIR)
        started: (date now), spec: $spec, shallow: $header.shallow
    }

    $job | to nuon | save ($dir | path join $JOB_FILE)
    touch ($dir | path join $LOG_FILE)
    let started = do { ^flock --exclusive ($jobs | path join $START_LOCK) $nu.current-exe --no-config-file $SELF start $id } | complete

    if $started.exit_code != 0 {
        rm --recursive --force $dir
        fail ($started.stderr | str trim)
    }

    metrics-update

    {id: $id}
}

def verb-status [device: string, local: bool, id: string]: nothing -> record {
    let job = job-load $id $device $local
    job-state (job-dir $id) (units-active) | insert kind $job.kind | insert submitted ($job.started | format date "%+")
}

def verb-get [device: string, local: bool, id: string]: nothing -> nothing {
    job-load $id $device $local | ignore
    let result = job-dir $id | path join $RESULT
    if not ($result | path exists) { fail $"($id) has no result" }
    ^cat $result
}

def verb-cancel [device: string, local: bool, id: string]: nothing -> record {
    job-load $id $device $local | ignore
    job-cancel (job-dir $id) $"cancelled by ($device)"
    metrics-update
    job-state (job-dir $id) (units-active)
}

# Removes this caller's finished oci jobs older than GC_AGE, unused images and volumes, cache past CACHE_TOTAL_MAX.
def verb-gc [device: string, local: bool]: nothing -> record {
    let longest = ($KIND_TIMEOUT_S | values | math max) * 1sec
    assert ($GC_AGE > $longest) $"verb-gc: a job may run ($longest) and is old after ($GC_AGE)"
    assert ($OCI_KINDS | all { $in not-in [$KIND_RUN $KIND_AGENT] }) "verb-gc: offload's own runs would go with the worker's jobs"
    let jobs = jobs-dir
    if not ($jobs | path exists) { return {removed: []} }
    let active = units-active
    let cutoff = (date now) - $GC_AGE

    let removed = ls $jobs | where type == dir | get name | where {|d|
        let job = try { open ($d | path join $JOB_FILE) } catch { return false }
        let state = job-state $d $active
        ($job.kind? in $OCI_KINDS and ($local or $job.client? == $device) and $state.state != "running"
            and (ls --directory $d | get 0.modified) < $cutoff)
    } | where {|d| unshare-rm $d } | path basename

    {removed: $removed, images: (images-gc), cache: (cache-trim 0 null), volumes: (volumes-gc $active)}
}

# Every answer is one JSON line on stdout but get's, which is the result tar; a refusal is {error} and exit 1.
def dispatch [device: string, original: string, local: bool]: nothing -> nothing {
    let result = try {
        if not ($device =~ $DEVICE) { fail "no device name" }
        let command = command-parse $original

        match $command.verb {
            "offer" => { verb-offer $device $local }
            "submit" => { verb-submit $device $local $command.arg }
            "status" => { verb-status $device $local $command.arg }
            "get" => { verb-get $device $local $command.arg; null }
            "cancel" => { verb-cancel $device $local $command.arg }
            "gc" => { verb-gc $device $local }
            _ => { error make {msg: $"dispatch: nothing answers ($command.verb)"} }
        }
    } catch {|e| {error: $e.msg} }

    if $result == null { return }
    print ($result | to json --raw)
    if $result.error? != null { exit 1 }
}

# A shallow checkout of exactly the commit: index-pack rejects a thin pack, the object walk proves the tree is whole.
def checkout [dir: path, commit: string, shallow: list<string>]: nothing -> path {
    assert ($commit =~ $COMMIT) $"checkout: ($commit) is no full commit id"
    assert ($shallow | all { $in =~ $COMMIT }) $"checkout: ($shallow) are no full commit ids"
    let src = $dir | path join $SOURCE_DIR
    let pack = $dir | path join $PACK_FILE
    let git = {GIT_CONFIG_NOSYSTEM: "1", GIT_CONFIG_GLOBAL: "/dev/null", GIT_TERMINAL_PROMPT: "0"}
    assert not ($src | path exists) $"checkout: ($src) holds a checkout already"

    with-env $git {
        ^git init --quiet $src
        let indexed = do { ^sh -c 'exec git -C "$1" index-pack --stdin --fsck-objects < "$2"' sh $src $pack } | complete
        if $indexed.exit_code != 0 { fail $"the pack is not the commit's complete closure: ($indexed.stderr | str trim)" }

        if (do { ^git -C $src cat-file -e $"($commit)^{commit}" } | complete).exit_code != 0 {
            fail $"the pack lacks ($commit)"
        }

        [$commit ...$shallow] | uniq | to text | save --force ($src | path join .git shallow)

        if (do { ^git -C $src rev-list --objects --quiet $commit } | complete).exit_code != 0 {
            fail "the pack is not the commit's complete closure: objects of its tree are missing"
        }

        ^git -C $src -c core.hooksPath=/dev/null -c advice.detachedHead=false checkout --quiet --detach $commit
    }

    rm --force $pack

    $src
}

def stamp-dir []: nothing -> path { jobs-dir | path dirname | path join images }

# Marks the image used now, for images-gc; the worker never removes an image it has no stamp of.
def image-stamp [hex: string]: nothing -> nothing {
    assert ($hex =~ $SHA256_HEX) $"image-stamp: images-gc would hand podman ($hex)"
    mkdir (stamp-dir)
    "" | save --force (stamp-dir | path join $hex)
}

# Loads the streamed archive's one image, config hashed before podman sees it, checked by id; a mismatch removes it all.
def image-load [archive: path, id: string]: nothing -> nothing {
    assert ($id =~ $IMAGE_ID) $"image-load: no config hashes to ($id)"
    assert ($archive | str starts-with "/") $"image-load: ($archive) depends on the working directory"
    let manifest = try { ^tar --extract --to-stdout --file $archive -- manifest.json | from json } catch {
        fail "the image is no docker-archive (no manifest.json)"
    }

    if ($manifest | describe) !~ '^(list|table)' or ($manifest | length) != 1 { fail "the image archive holds not exactly one image" }
    let config = $manifest.0.Config?
    if not (is-string $config) or not ($config =~ $ARCHIVE_CONFIG) { fail "the image archive's config member is malformed" }
    let digest = ^tar --extract --to-stdout --file $archive -- $config | ^sha256sum | split row " " | first
    if $"sha256:($digest)" != $id { fail $"the streamed image is sha256:($digest), not the pinned ($id)" }
    let hex = image-hex $id
    let loaded = do { ^podman load --quiet --input $archive } | complete
    rm --force $archive

    if $loaded.exit_code != 0 or not (image-exists $hex) {
        let names = $loaded.stdout | parse --regex '(?m)^Loaded image(?:\(s\))?: (?<ref>\S+)$' | get ref
        for ref in $names { do { ^podman rmi --force $ref } | complete | ignore }
        fail $"loading the image did not give ($id)"
    }

    do { ^podman untag $hex } | complete | ignore

    image-stamp $hex
}

# The id the job runs by: a pinned id as it is (a localhost name never resolved), a registry digest pulled if absent.
def image-resolve [ref: string]: nothing -> string {
    assert ($ref =~ $IMAGE_ID or $ref =~ $OCI_IMAGE) $"image-resolve: ($ref) is not pinned by a digest"
    let pin = image-pin $ref

    if $pin != null {
        if not (image-exists (image-hex $pin)) { fail $"image ($pin) is not on this worker" }
        return (image-hex $pin)
    }

    if not (image-exists $ref) { ^podman pull --quiet $ref | ignore }
    ^podman image inspect --format "{{.Id}}" $ref | str trim | image-hex $in
}

def images-gc []: nothing -> list<string> {
    assert ($IMAGE_UNUSED > $GC_AGE) $"images-gc: an image goes after ($IMAGE_UNUSED), before the jobs that name it"
    let dir = stamp-dir
    if not ($dir | path exists) { return [] }
    let cutoff = (date now) - $IMAGE_UNUSED

    ls $dir | where modified < $cutoff | get name | each {|stamp|
        let hex = $stamp | path basename
        let removed = (do { ^podman rmi $hex } | complete).exit_code == 0 or not (image-exists $hex)
        if $removed { rm --force $stamp; $"sha256:($hex)" }
    } | compact
}

def cache-root []: nothing -> path {
    let cache = $env.XDG_CACHE_HOME? | default ($nu.home-dir | path join .cache)
    assert ($cache | str starts-with "/") $"cache-root: XDG_CACHE_HOME is ($cache), no absolute path"
    $cache | path join offload
}

def tree-bytes [path: path]: nothing -> int {
    assert ($path | str starts-with "/") $"tree-bytes: ($path) depends on the working directory"
    let got = do { ^podman unshare du --summarize --bytes -- $path } | complete
    if $got.exit_code != 0 { return 0 }
    $got.stdout | split row "\t" | first | into int
}

# The entries below root, each a dir named by its key with a stamp of its last use.
def cache-entries [root: path]: nothing -> list<record> {
    assert ($root | str starts-with "/") $"cache-entries: ($root) depends on the working directory"
    if not ($root | path exists) { return [] }

    ls $root | where type == dir and ($it.name | path basename) =~ $SHA256_HEX | each {|d|
        let used = try { ls ($d.name | path join $CACHE_USED) | get 0.modified } catch { $d.modified }
        {key: ($d.name | path basename), bytes: (tree-bytes $d.name), used: $used}
    }
}

# Evicts least recently used entries until the rest and incoming bytes fit CACHE_TOTAL_MAX; the evicted keys.
def cache-trim [incoming: int, keep: any]: nothing -> list<string> {
    assert ($CACHE_KEY_MAX <= $CACHE_TOTAL_MAX) $"cache-trim: an entry of ($CACHE_KEY_MAX) bytes never fits"
    assert ($incoming <= $CACHE_KEY_MAX) $"cache-trim: ($incoming) bytes are over one entry's cap"
    assert ($keep == null or $keep =~ $SHA256_HEX) $"cache-trim: no entry is named ($keep)"
    let root = cache-root

    # a save cut off midway leaves its hidden staging dir
    if ($root | path exists) {
        ls --all $root | where type == dir and ($it.name | path basename | str starts-with ".") and modified < ((date now) - 1day)
        | each { unshare-rm $in.name } | ignore
    }

    let evict = cache-evict (cache-entries $root) $CACHE_TOTAL_MAX $incoming $keep
    assert ($keep not-in $evict) $"cache-trim: the entry ($keep) is about to be replaced, not evicted"
    for key in $evict { unshare-rm (cache-root | path join $key) | ignore }

    $evict
}

def volume-root []: nothing -> path { cache-root | path join volumes }

# The device's volume for repo, made on first use and never copied; before the job starts the least recently used others
# go until all fit VOLUME_MAX, and one over the cap by itself starts empty.
def volume-open [device: string, repo: string]: nothing -> path {
    assert ($device =~ $DEVICE) $"volume-open: ($device) is no device name"
    assert ($repo =~ $REPO_NAME) $"volume-open: ($repo) is no repo name"
    let root = volume-root
    let key = [$device $repo] | str join "\n" | hash sha256
    let entry = $root | path join $key
    let tree = $entry | path join $CACHE_TREE
    let entries = cache-entries $root
    let own = $entries | where key == $key | get --optional 0.bytes | default 0

    if $own > $VOLUME_MAX {
        print --stderr $"offload worker: the volume holds ($own) bytes, over ($VOLUME_MAX): emptied, this job starts cold"
        if not (unshare-rm $entry) { fail "the volume is over its cap and could not be emptied" }
    }

    let kept = if $own > $VOLUME_MAX { 0 } else { $own }
    for old in (cache-evict $entries $VOLUME_MAX $kept $key) {
        print --stderr $"offload worker: volume ($old) removed to make room"
        if not (unshare-rm ($root | path join $old)) { fail $"volume ($old) could not be removed to make room" }
    }

    mkdir $tree
    ^chmod 755 $tree
    "" | save --force ($entry | path join $CACHE_USED)

    $tree
}

# Removes the volumes no job used for VOLUME_UNUSED; none while a job runs, it may hold one.
def volumes-gc [active: list<string>]: nothing -> list<string> {
    let longest = ($KIND_TIMEOUT_S | values | math max) * 1sec
    assert ($VOLUME_UNUSED > $longest) $"volumes-gc: a job of ($longest) outlives its volume"
    let root = volume-root
    if ($active | is-not-empty) or not ($root | path exists) { return [] }
    let cutoff = (date now) - $VOLUME_UNUSED

    ls $root | where type == dir and ($it.name | path basename) =~ $SHA256_HEX | get name | where {|entry|
        let used = $entry | path join $CACHE_USED
        # one without its stamp was cut off while it was made
        not ($used | path exists) or (ls $used | get 0.modified) < $cutoff
    } | where {|entry| unshare-rm $entry } | path basename
}

# Whether any symlink under path resolves outside root: a cached path never carries one out of the checkout.
def links-escape [root: path, path: path]: nothing -> bool {
    assert ($path | str starts-with $"($root)/") $"links-escape: ($path) is not below ($root)"
    let real = ^realpath -- $root | str trim
    let got = do { ^podman unshare find $path -type l -exec realpath --canonicalize-missing -- "{}" + } | complete
    if $got.exit_code != 0 { return true }
    $got.stdout | lines | where $it != "" | any { not (target-inside $real $in) }
}

# Only before the job runs: the job can write .git/config, whose core.fsmonitor a later git run would run on the host.
def tracked [src: path, path: string]: nothing -> bool {
    assert (path-inside-valid $path) $"tracked: ($path) is no path of the checkout"
    (^git --literal-pathspecs -C $src ls-files -- $path | str trim | is-not-empty)
}

# Restores the key's cached paths where nothing is yet, never through or carrying a link out of the checkout.
def cache-restore [src: path, key: string, paths: list<string>]: nothing -> nothing {
    assert ($key =~ $SHA256_HEX) $"cache-restore: no entry is named ($key)"
    assert ($paths | all { path-inside-valid $in }) $"cache-restore: ($paths) leave the checkout"
    let entry = cache-root | path join $key
    if not ($entry | path exists) { return }

    for p in $paths {
        let cached = $entry | path join $CACHE_TREE $p
        if not ($cached | path exists --no-symlink) { continue }
        let dest = $src | path join $p
        let target = ^realpath --canonicalize-missing -- $dest | str trim

        if not (target-inside (^realpath -- $src | str trim) $target) or ($dest | path exists --no-symlink) {
            print --stderr $"offload worker: cache ($p) not restored: present or through a link out"
            continue
        }

        unshare-copy $cached $dest

        if (links-escape $src $dest) {
            print --stderr $"offload worker: cache ($p) carried a link out of the checkout; dropped"
            unshare-rm $dest | ignore
        }
    }

    "" | save --force ($entry | path join $CACHE_USED)
}

# Saves the paths after an exit 0: inside the checkout, no link out, at most CACHE_KEY_MAX; older entries make room.
def cache-save [src: path, key: string, paths: list<string>]: nothing -> nothing {
    assert ($key =~ $SHA256_HEX) $"cache-save: no entry is named ($key)"
    assert ($paths | all { path-inside-valid $in }) $"cache-save: ($paths) leave the checkout"
    let kept = $paths | where {|p| (inside $src $p) != null }
    if ($kept | is-empty) { return }

    if ($kept | any {|p| links-escape $src ($src | path join $p) }) {
        print --stderr "offload worker: cache not saved: a path holds a link out of the checkout"
        return
    }

    let bytes = $kept | reduce --fold 0 {|p, acc| $acc + (tree-bytes ($src | path join $p)) }
    if $bytes > $CACHE_KEY_MAX { print --stderr $"offload worker: cache not saved: ($bytes) bytes over ($CACHE_KEY_MAX)"; return }
    cache-trim $bytes $key | ignore
    let root = cache-root
    mkdir $root
    let entry = $root | path join $key
    let fresh = $root | path join $".($key).(random binary $NONCE_BYTES | encode hex --lower)"
    for p in $kept { unshare-copy ($src | path join $p) ($fresh | path join $CACHE_TREE $p) }
    "" | save --force ($fresh | path join $CACHE_USED)
    if ($entry | path exists) { unshare-rm $entry | ignore }

    ^mv $fresh $entry
}

# path below root after symlinks, null when it leaves root or is absent; checked in podman's user namespace
def inside [root: path, path: string]: nothing -> any {
    assert (path-inside-valid $path) $"inside: ($path) is no path below ($root)"
    let real = do { ^podman unshare realpath -e -- ($root | path join $path) } | complete
    if $real.exit_code != 0 { return null }
    let real = $real.stdout | str trim
    if (target-inside (^realpath -- $root | str trim) $real) { $real }
}

# The peak memory of the calling unit's cgroup, its processes and containers together.
export def peak-mib []: nothing -> int {
    let cgroup = open /proc/self/cgroup | lines | where ($it | str starts-with "0::") | get --optional 0 | default "0::/"
        | str substring 3..
    try { open --raw $"/sys/fs/cgroup($cgroup)/memory.peak" | str trim | into int | $in // 1048576 } catch { 0 }
}

# Why the job failed, on the unit's log and as its error file.
def job-error [dir: path, msg: string]: nothing -> nothing {
    print --stderr $"offload worker: ($msg)"
    $msg | save --force ($dir | path join $ERROR_FILE)
}

# volume: the host dir mounted read-write at VOLUME_MOUNT, null without one.
def podman-argv [job: record, src: path, image: string, volume: any]: nothing -> list<string> {
    assert ($image =~ $SHA256_HEX) $"podman-argv: ($image) is a name, the job runs by id"
    assert not ($src | str contains ",") $"podman-argv: a comma in ($src) would end the mount's src"
    assert (not $job.spec.network or $job.spec.kind in $NETWORK_KINDS) $"podman-argv: ($job.spec.kind) may not use the network"
    assert ($volume == null or not ($volume | str contains ",")) $"podman-argv: a comma in ($volume) would end the mount's src"
    let spec = $job.spec
    let rooted = $spec.kind in $ROOT_KINDS
    let sandbox = if $rooted { [--cap-drop=ALL $"--cap-add=($ROOT_CAPS | str join ',')"] } else { [--read-only --env=HOME=/tmp] }
    let mounts = if $volume == null { [] } else { [$"--mount=type=bind,src=($volume),dst=($VOLUME_MOUNT)"] }
    let workdir = if $spec.workdir == "." { $SANDBOX } else { $SANDBOX | path join $spec.workdir }
    assert (target-inside $SANDBOX $workdir) $"podman-argv: the workdir ($workdir) is outside the mounted checkout"

    [
        --runtime=crun --cgroup-manager=cgroupfs run --rm --cgroups=disabled --pull=never --log-driver=passthrough
        $"--name=(unit-name $job.job | str replace '.service' '')"
        $"--network=(if $spec.network { 'pasta' } else { 'none' })"
        ...$sandbox --security-opt=no-new-privileges $"--timeout=($spec.timeoutS)"
        ...$mounts
        $"--mount=type=bind,src=($src),dst=($SANDBOX)" $"--workdir=($workdir)"
        $image ...$spec.command
    ]
}

# Keeps the machine awake until this process ends, beside the job: a refused lock is only logged, the job runs anyway.
def sleep-hold [id: string]: nothing -> nothing {
    let runner = $nu.pid
    assert ($id != "") "sleep-hold: a lock that names no job"
    let holder = job spawn {
        let run = (^systemd-inhibit --no-ask-password --what=sleep --mode=block --who=offload $"--why=job ($id)"
            tail $"--pid=($runner)" --follow /dev/null) | complete
        print --stderr $"offload worker: no sleep lock, this machine may suspend under ($id): ($run.stderr | str trim)"
    }
    assert ($holder > 0) $"sleep-hold: ($id) would wait for its own end"
}

# The unit's command: checkout, image, cache restore, run by image id, result tar, cache save on exit 0; result stays.
def "main run" [id: string]: nothing -> nothing {
    let dir = job-dir $id
    let job = open ($dir | path join $JOB_FILE)
    let started = date now
    let cache = $job.spec.cache?.paths?
    assert equal $job.job $id "main run: the job file is another job's"
    assert equal $job.commit $job.spec.commit "main run: the record and its spec name two commits"
    assert equal $job.kind $job.spec.kind "main run: the record and its spec name two kinds"
    assert (path-inside-valid $job.spec.output) $"main run: the output ($job.spec.output) leaves the checkout"
    assert not ($dir | path join $EXIT_FILE | path exists) $"main run: ($id) ended already"
    sleep-hold $id

    let attempt = try {
        let src = checkout $dir $job.commit ($job.shallow? | default [])
        if (inside $src $job.spec.workdir) == null { fail $"workdir ($job.spec.workdir) is not inside the checkout" }
        let archive = $dir | path join $IMAGE_FILE
        if ($archive | path exists) { image-load $archive (image-pin $job.spec.toolchain.oci) }
        let image = image-resolve $job.spec.toolchain.oci
        image-stamp $image
        let key = if $cache != null { cache-key $job.client $job.spec.repo $"sha256:($image)" }

        if $key != null {
            let bad = $cache | where { tracked $src $in }
            if ($bad | is-not-empty) { fail $"cache paths ($bad | str join ', ') are tracked" }
            cache-restore $src $key $cache
        }

        let volume = if ($job.spec.volume? | default false) { volume-open $job.client $job.spec.repo }
        let podman = [podman ...(podman-argv $job $src $image $volume)]
        let argv = if $job.spec.kind in $ROOT_KINDS { [aa-exec $"--profile=($ROOT_PROFILE)" -- ...$podman] } else { $podman }
        let code = try { run-external ...$argv; 0 } catch { [$env.LAST_EXIT_CODE 1] | math max }

        {code: $code, key: $key}
    } catch {|e|
        job-error $dir $e.msg
        {code: 1, key: null}
    }

    let code = $attempt.code
    let ended = date now
    let src = $dir | path join $SOURCE_DIR
    let output = if $code == 0 and ($src | path exists) { inside $src $job.spec.output }

    # the container's other uids own part of the output: packed and removed inside podman's user namespace
    let sha = if $output != null {
        try {
            ^podman unshare tar --create --zstd --file ($dir | path join $ARTIFACT) --directory $src -- $job.spec.output
            ^sha256sum ($dir | path join $ARTIFACT) | split row " " | first
        } catch { null }
    }

    let exit = if $code == 0 and $sha == null {
        job-error $dir $"output ($job.spec.output) is missing, outside the checkout or unreadable"
        1
    } else { $code }

    let peak = peak-mib
    let version = open --raw $SELF | hash sha256 | str substring 0..<12
    let run = {started: $started, ended: $ended, exit: $exit, peakMiB: $peak, sha256: $sha}

    manifest-build $job $run {host: (sys host | get hostname), version: $version} | to json --indent 2
    | save --force ($dir | path join $MANIFEST)

    if $exit == 0 and $attempt.key != null {
        try { cache-save $src $attempt.key $cache } catch {|e| print --stderr $"offload worker: cache not saved: ($e.msg)" }
    }

    let members = [$MANIFEST] ++ (if $sha != null { [$ARTIFACT] } else { [] })
    ^tar --create --file ($dir | path join $RESULT) --directory $dir -- ...$members
    if ($src | path exists) { unshare-rm $src | ignore }
    rm --force ($dir | path join $ARTIFACT) ($dir | path join $IMAGE_FILE) ($dir | path join $PACK_FILE)
    $exit | into string | save --force ($dir | path join $EXIT_FILE)
    metrics-finished $id $job.kind $exit $started $ended $peak

    exit $exit
}

# Run by submit under the start lock: the running check and the unit's start are one step for concurrent submits.
def "main start" [id: string]: nothing -> nothing {
    if (units-active | length) >= $RUNNING_MAX {
        print --stderr "refused: a job is running"
        exit 1
    }

    let dir = job-dir $id
    let spec = open ($dir | path join $JOB_FILE) | get spec
    let log = $dir | path join $LOG_FILE
    assert ($NICE in -20..19) $"main start: systemd takes no Nice of ($NICE)"
    assert ($spec.memoryMiB >= $MEMORY_MIN_MIB) $"main start: ($id) may use ($spec.memoryMiB) MiB, no job starts in that"
    assert ($spec.cpus > 0) $"main start: ($id) may use ($spec.cpus) CPUs"
    assert ($IO_WEIGHT in 1..10000) $"main start: systemd takes no IOWeight of ($IO_WEIGHT)"
    assert ($spec.timeoutS > 0) $"main start: podman takes a timeout of ($spec.timeoutS) as none"
    assert ($RUNTIME_MARGIN_S > 0) "main start: systemd would end the job before podman's own timeout"

    let props = [
        $"MemoryMax=($spec.memoryMiB)M" "MemorySwapMax=0" $"CPUQuota=($spec.cpus * 100 | math round)%"
        $"IOWeight=($IO_WEIGHT)" $"Nice=($NICE)" $"RuntimeMaxSec=($spec.timeoutS + $RUNTIME_MARGIN_S)"
        $"TasksMax=($TASKS_MAX)" $"StandardOutput=append:($log)" $"StandardError=append:($log)"
    ]

    with-env (manager-env) {
        (^systemd-run --user --quiet --collect $"--unit=(unit-name $id)" $"--slice=($SLICE)"
            $"--description=offload ($id)" $"--working-directory=($dir)" ...($props | each { $"--property=($in)" })
            $nu.current-exe --no-config-file $SELF run $id)
    }
}

# Run by offload-enforce.path on a gate change: while the desktop is busy, cancels every running job of this manager,
# the worker's and those offload host start ran; exit 1 when one was not marked or did not stop.
def "main enforce" []: nothing -> nothing {
    assert ($STOP_WAIT < $ENFORCE_TIMEOUT) $"main enforce: systemd ends the service before a stop's ($STOP_WAIT) are over"
    let reasons = gate-now
    if ($reasons | is-empty) { return }
    let ids = [...(units-active) ...(units-active $RUN_DATE_DIGITS)]
    assert equal ($ids | uniq --repeated) [] "main enforce: a job counts as the worker's and as a run"
    if ($ids | is-empty) { return }
    let reason = $"desktop busy: ($reasons | str join '; ')"

    let unmarked = $ids | each {|id|
        try { job-mark (jobs-dir | path join $id) $reason | ignore } catch {|e| $"($id) not marked cancelled: ($e.msg)" }
    } | compact

    let failed = [...$unmarked (units-stop $ids)] | compact
    for id in $ids { print --stderr $"offload: cancelled ($id): ($reason)" }
    metrics-update

    if ($failed | is-not-empty) {
        for f in $failed { print --stderr $"offload: ($f)" }
        exit 1
    }
}

# The forced command of a device's key: its original command is the request, nothing else of ssh's.
def "main serve" [device: string]: nothing -> nothing {
    hide-env --ignore-errors OFFLOAD_ROOT
    assert ($env.OFFLOAD_ROOT? == null) "main serve: a client could move the trust and gate dirs"
    dispatch $device ($env.SSH_ORIGINAL_COMMAND? | default "") false
}

# A client running as the caller's own user (offload worker): this desktop itself needs no consent.
def "main local" [device: string, command: string]: nothing -> nothing {
    let here = $device == (sys host | get hostname) and $env.SSH_CONNECTION? == null
    dispatch $device $command $here
}

def main []: nothing -> nothing {
    print --stderr "usage: worker.nu serve <device> | local <device> <command> | start <id> | run <id> | enforce"
    exit 2
}
