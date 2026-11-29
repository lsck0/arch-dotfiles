# Pinned downloads: files by sha256, git trees by commit.

use state.nu [state-dir path-kind xdg file-trim tmp-dir-run path-swap]
use online.nu [remote-pending]

# git has no retry of its own: a remote's 5xx or 429 gets these waits before the fetch fails (curl retries files itself)
const GIT_RETRY_WAITS = [5sec 20sec]
# a dead connection never errors on its own (VM run b2r: a 3 min link drop hung git lfs pull for 2 h): git's own http
# (a fetch, a partial clone's lazy blob fetch) gives up under 1 kB/s for a minute, as curl's downloads below do, and
# git-lfs's client after 30 s without a read or write, its default pinned. As -c, they reach git-lfs and its own gits.
export const GIT_STALL_LIMITS = [-c http.lowSpeedLimit=1024 -c http.lowSpeedTime=60 -c lfs.activitytimeout=30]

def fetch-cache []: nothing -> path {
    if (is-admin) { "/var/cache/dotfiles/fetch" } else { xdg cache dotfiles fetch }
}

def stamp [dest: path]: nothing -> path {
    state-dir | path join fetched ($dest | path expand | hash sha256)
}

export def fetch-file-done [sha256: string, dest: path]: nothing -> bool {
    ($dest | path exists) and (file-trim (stamp $dest)) == $sha256
}

# A download already in the cache needs no network to land.
export def fetch-file-cached [sha256: string]: nothing -> bool {
    fetch-cache | path join $sha256 | path exists
}

# Done once HEAD is the commit and every submodule is checked out at its recorded commit: the submodule update runs
# after the checkout, so an interrupted one shows as - (missing), + (other commit) or U (conflict).
export def fetch-git-done [commit: string, dir: path]: nothing -> bool {
    if (^git -C $dir rev-parse HEAD | complete | get stdout | str trim) != $commit { return false }
    let subs = ^git -C $dir submodule status --recursive | complete
    $subs.exit_code == 0 and ($subs.stdout | lines | all {|l| ($l | str substring 0..<1) not-in ["-" "+" "U"] })
}

def extract [archive: path, into: path]: nothing -> nothing {
    mkdir $into
    # bsdtar reads zip and every tar; unzip is confined to the file-tool profile, which refuses root's writes outside /tmp
    ^bsdtar -xof $archive -C $into
}

# --extract names an archive member, or . for all; --in-place keeps an existing file's inode for watchers.
export def fetch-file-run [url: string, sha256: string, dest: path, --mode: string = "644", --extract: string, --in-place]: nothing -> nothing {
    let cached = fetch-cache | path join $sha256
    if not ($cached | path exists) {
        mkdir ($cached | path dirname)
        # --retry-all-errors: mirrors drop mid-transfer outside curl's default set; -C - resumes
        # --speed-limit/--speed-time: a stalled mirror never errors on its own, so under 1 kB/s for a minute is one
        let got = (^curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors --speed-limit 1024 --speed-time 60
            -C - -o $"($cached).part" $url | complete)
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
    mkdir ($dest | path dirname)
    let next = $"($dest).dot-new"
    rm --recursive --force $next
    if $extract == null {
        ^install -m $mode $cached $next
    } else if $extract == "." {
        extract $cached $next
    } else {
        # beside dest, so the member moves into place by a rename
        tmp-dir-run --parent ($dest | path dirname) {|tmp|
            extract $cached $tmp
            let member = $tmp | path join $extract
            if (path-kind $member) == "dir" { mv $member $next } else { ^install -m $mode $member $next }
        }
    }
    if $in_place and (path-kind $dest) == "file" and (path-kind $next) == "file" {
        ^chmod u+w,go-rwx $dest
        ^cp $next $dest
        ^chmod $mode $dest
        rm $next
    } else {
        path-swap $next $dest
    }
    mkdir (stamp $dest | path dirname)
    $sha256 | save --force (stamp $dest)
}

# A shallow checkout of url at commit in dir, submodules included.
export def fetch-git-run [url: string, commit: string, dir: path]: nothing -> nothing {
    if (fetch-git-done $commit $dir) { return }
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
}
