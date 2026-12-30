# Pinned downloads: files by sha256, git trees by commit.

use std/assert
use state.nu [dir-create state-dir cache-dir path-kind file-trim path-swap file-replace-in-place]
use online.nu [remote-pending]
use log.nu [log-note]

# git has no retry of its own: a remote's 5xx or 429 gets these waits before the fetch fails (curl retries files itself)
const GIT_RETRY_WAITS = [5sec 20sec]
# a dead connection never errors: git http gives up under 1 kB/s for 60 s, git-lfs after 30 s idle; -c reaches lfs
export const GIT_STALL_LIMITS = [-c http.lowSpeedLimit=1024 -c http.lowSpeedTime=60 -c lfs.activitytimeout=30]
# a file download under 100 kB/s for 60 s has stalled or hit a trickling mirror: curl drops it and retries, resuming;
# a link that never connects gives up after 30 s a try, not curl's default 300 s
const CURL_STALL_LIMITS = [--connect-timeout 30 --speed-limit 102400 --speed-time 60]
const CURL_RETRY = [--retry 5 --retry-delay 3 --retry-all-errors]
# a long download says how far it got this often, so a slow one never reads as a hung run
const PROGRESS_INTERVAL = 30sec
const PROGRESS_POLL = 1sec
# curl's: the server answers a resume with the whole file, or refuses the range
const CURL_RANGE_REFUSED = 33
const SHA256 = '^[0-9a-f]{64}$'

const GIT_COMMIT = '^([0-9a-f]{40}|[0-9a-f]{64})$'
const MODE = '^[0-7]{3,4}$'

def fetch-cache []: nothing -> path {
    cache-dir fetch
}

def stamp [dest: path]: nothing -> path {
    assert ($dest != "") "stamp: a fetch that lands nowhere"
    state-dir | path join fetched ($dest | path expand | hash sha256)
}

export def fetch-file-done [sha256: string, dest: path]: nothing -> bool {
    assert ($sha256 =~ $SHA256) $"fetch-file-done: ($dest) is pinned to ($sha256), no sha256"
    ($dest | path exists) and (file-trim (stamp $dest)) == $sha256
}

# A download already in the cache needs no network to land.
export def fetch-file-cached [sha256: string]: nothing -> bool {
    assert ($sha256 =~ $SHA256) $"fetch-file-cached: ($sha256) is no sha256"
    fetch-cache | path join $sha256 | path exists
}

# Done once HEAD is the commit and every submodule is at its recorded one: an interrupted update shows -, + or U.
export def fetch-git-done [commit: string, dir: path]: nothing -> bool {
    assert ($commit =~ $GIT_COMMIT) $"fetch-git-done: ($dir) is pinned to ($commit), no commit"
    if (^git -C $dir rev-parse HEAD | complete | get stdout | str trim) != $commit { return false }
    let subs = ^git -C $dir submodule status --recursive | complete
    $subs.exit_code == 0 and ($subs.stdout | lines | all {|l| ($l | str substring 0..<1) not-in ["-" "+" "U"] })
}

def extract [archive: path, into: path]: nothing -> nothing {
    assert ($into != $archive) $"extract: ($archive) into itself"
    assert ($archive | path exists) $"extract: no archive at ($archive)"
    dir-create $into
    # bsdtar reads zip and every tar; unzip is confined to the file-tool profile, which refuses root's writes outside /tmp
    ^bsdtar -xof $archive -C $into
}

# Downloads url into part, resuming one there; a server that cannot resume starts it over, once.
def curl-progress [url: string, part: path, name: string]: nothing -> record {
    assert ($url =~ '^\w+://') $"curl-progress: ($url) is no url"
    assert ($part | str starts-with "/") $"curl-progress: ($part) depends on the working directory"
    let resumed = curl-attempt $url $part $name
    if $resumed.exit_code != $CURL_RANGE_REFUSED { return $resumed }
    # kept, it would fail every later run the same way
    log-note $"($name): the server cannot resume a download, starting over"
    rm --force $part
    curl-attempt $url $part $name
}

# One curl of url into part, saying every PROGRESS_INTERVAL how much has landed; curl's complete record.
def curl-attempt [url: string, part: path, name: string]: nothing -> record {
    assert ($name != "") $"curl-attempt: ($url) reports its progress for no file"
    assert ($part != $url) $"curl-attempt: ($url) onto itself"
    let result = $"($part).result"
    rm --force $result
    # a job, so this thread can report; a step timeout still ends curl, which carries the run's environment mark
    let download = job spawn {
        ^curl -fsSL ...$CURL_RETRY ...$CURL_STALL_LIMITS -C - -o $part $url | complete | to nuon | save --force $result
    }

    mut waited = 0sec
    while $download in (job list | get id) {
        sleep $PROGRESS_POLL
        $waited += $PROGRESS_POLL
        if $waited mod $PROGRESS_INTERVAL == 0sec {
            let landed = if ($part | path exists) { ls $part | get 0.size } else { 0B }
            print --stderr $"fetch ($name): ($landed) after ($waited)"
        }
    }

    # a job that died before saving says nothing of its own: name it
    if not ($result | path exists) { error make {msg: $"download of ($url) ended without a result"} }
    let got = open --raw $result | from nuon
    rm --force $result
    $got
}

# --extract names an archive member, or . for all; --in-place keeps an existing file's inode for watchers.
export def fetch-file-run [url: string, sha256: string, dest: path, --mode: string = "644", --extract: string, --in-place]: nothing -> nothing {
    assert ($sha256 =~ $SHA256) $"fetch-file-run: ($url) is pinned to ($sha256), no sha256"
    assert ($mode =~ $MODE) $"fetch-file-run ($dest): no mode ($mode)"
    assert ($extract == null or $extract !~ '^/|^$|(^|/)\.\.(/|$)') $"fetch-file-run ($dest): ($extract) lies outside the archive"
    let cached = fetch-cache | path join $sha256

    if not ($cached | path exists) {
        dir-create ($cached | path dirname)

        # mirrors drop mid-transfer outside curl's default retry set
        let got = curl-progress $url $"($cached).part" ($dest | path basename)

        if $got.exit_code != 0 { error make {msg: $"download of ($url) failed: ($got.stderr | str trim | lines | last)"} }

        if (^sha256sum $"($cached).part" | split row " " | first) != $sha256 {
            rm --force $"($cached).part"
            error make {msg: $"($url) does not match its pinned sha256 ($sha256)"}
        }

        mv --force $"($cached).part" $cached
    } else {
        # base/cleanup's tmpfiles rule ages the cache by its newest timestamp: a blob still in use stays
        ^touch --no-create $cached
    }

    dir-create ($dest | path dirname)
    let next = $"($dest).dot-new"
    # beside dest, so the member moves into place by a rename; a fixed name, so a run killed mid-extract leaves no
    # archive's worth of orphan behind once this dest is fetched again
    let unpack = $"($dest).dot-extract"

    rm --recursive --force $next $unpack

    if $extract == null {
        ^install -m $mode $cached $next
    } else if $extract == "." {
        extract $cached $next
    } else {
        try {
            extract $cached $unpack
            let member = $unpack | path join $extract
            if (path-kind $member) == "dir" { mv $member $next } else { ^install -m $mode $member $next }
        } catch {|e| rm --recursive --force $unpack; error make $e }

        rm --recursive --force $unpack
    }

    if $in_place and (path-kind $dest) == "file" and (path-kind $next) == "file" {
        file-replace-in-place $next $dest $mode
    } else {
        path-swap $next $dest
    }

    dir-create (stamp $dest | path dirname)
    $sha256 | save --force (stamp $dest)
    assert (fetch-file-done $sha256 $dest) $"fetch-file-run: ($dest) would be fetched again, its stamp does not say ($sha256)"
    assert ((path-kind $next) != "dir") $"fetch-file-run: ($next) left beside ($dest)"
}

# A pinned file too big for a second copy in the cache: the partial, named by its pin and resumed, lands at dest itself.
export def fetch-file-large [url: string, sha256: string, dest: path]: nothing -> nothing {
    assert ($sha256 =~ $SHA256) $"fetch-file-large: ($url) is pinned to ($sha256), no sha256"
    dir-create ($dest | path dirname)
    let part = $"($dest).($sha256).part"
    let got = curl-progress $url $part ($dest | path basename)
    if $got.exit_code != 0 { error make {msg: $"download of ($url) failed: ($got.stderr | str trim | lines | last)"} }
    let landed = ^sha256sum $part | split row " " | first

    if $landed != $sha256 {
        rm --force $part
        error make {msg: $"($url) is ($landed), pinned ($sha256); removed"}
    }

    mv --force $part $dest
}

# A file that has no pin, an index or a checksum list: dest changes only once all of it landed. curl's complete record.
export def fetch-unpinned [url: string, dest: path, --timeout: duration = 60sec]: nothing -> record {
    assert ($dest | str starts-with "/") $"fetch-unpinned: ($dest) depends on the working directory"
    assert ($timeout > 0sec) $"fetch-unpinned: a timeout of ($timeout)"
    dir-create ($dest | path dirname)
    let part = $"($dest).tmp"
    let got = ^curl -fsSL --max-time ($timeout / 1sec) -o $part $url | complete
    if $got.exit_code == 0 { mv --force $part $dest } else { rm --force $part }
    $got
}

# Whether a git process works in dir or below it: git -C changes into it, so the process's own cwd tells.
def git-running [dir: path]: nothing -> bool {
    assert ($dir | str starts-with "/") $"git-running: ($dir) depends on the working directory"
    let real = $dir | path expand
    let pids = ^pgrep -x git | complete | get stdout | lines
    assert ($pids | all { $in =~ '^\d+$' }) $"git-running: pgrep answers ($pids | str join ' ')"
    # another user's cwd is unreadable, and that user has no business in this checkout
    $pids | any {|pid|
        let cwd = ^readlink $"/proc/($pid)/cwd" | complete | get stdout | str trim
        $cwd == $real or ($cwd | str starts-with $"($real)/")
    }
}

# Removes the locks a git killed in dir (a power loss) left, on which every later one fails; never while a git runs
# there. The checkout itself stays: a tool may keep its own files in it.
def git-locks-clear [dir: path]: nothing -> nothing {
    let git_dir = $dir | path join .git
    assert ($dir | str starts-with "/") $"git-locks-clear: ($git_dir) depends on the working directory"
    if (path-kind $git_dir) != "dir" { return }
    let locks = ^find $git_dir -type f -name "*.lock" | lines
    if ($locks | is-empty) or (git-running $dir) { return }
    assert ($locks | all { str starts-with $"($git_dir)/" }) $"git-locks-clear: a lock outside ($git_dir)"
    log-note $"($dir): removing what a killed git left locked: ($locks | path basename | str join ' ')"
    rm --force ...$locks
}

# A shallow checkout of url at commit in dir, submodules included.
export def fetch-git-run [url: string, commit: string, dir: path]: nothing -> nothing {
    assert ($commit =~ $GIT_COMMIT) $"fetch-git-run: ($url) is pinned to ($commit), no commit"
    if (fetch-git-done $commit $dir) { return }
    git-locks-clear $dir
    ^git init -q $dir
    mut got = ^git -C $dir ...$GIT_STALL_LIMITS fetch -q --depth 1 $url $commit | complete

    for wait in $GIT_RETRY_WAITS {
        if $got.exit_code == 0 or (remote-pending $got.stderr) == null { break }
        sleep $wait
        $got = ^git -C $dir ...$GIT_STALL_LIMITS fetch -q --depth 1 $url $commit | complete
    }

    if $got.exit_code != 0 { error make {msg: $"git fetch of ($url) failed: ($got.stderr | str trim | lines | last)"} }
    ^git -C $dir -c advice.detachedHead=false checkout -q $commit
    ^git -C $dir ...$GIT_STALL_LIMITS submodule -q update --init --recursive --depth 1
    assert (fetch-git-done $commit $dir) $"fetch-git-run: ($dir) is not at ($commit) after its checkout"
}
