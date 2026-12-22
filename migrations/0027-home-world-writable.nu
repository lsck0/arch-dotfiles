# An install chain whose dot process raced nu's mkdir to umask 0 left the home world-writable: what this user owns
# there and others may write loses go+w, as umask 022 would have made it. Symlinks, sockets, devices, fifos and sticky
# dirs keep their mode; network and fuse mounts and podman's storage, whose image layers mean their modes, are not walked.
use log.nu [log-note log-warn]

const MOUNTS_SKIPPED = [9p cifs fuse fuse.sshfs fuseblk nfs nfs4 smb3 virtiofs]

export def up []: nothing -> nothing {
    let data = $env.XDG_DATA_HOME? | default ($nu.home-dir | path join .local share)
    let mounts = $MOUNTS_SKIPPED | each {|type| [-o -fstype $type] } | flatten
    let pruned = [-path ($data | path join containers "*")] ++ $mounts
    let run = (^find $nu.home-dir "(" ...$pruned ")" -prune -o -uid (^id -u | str trim) -perm -o+w
        ! -type l ! -type s ! -type c ! -type b ! -type p ! "(" -type d -perm -1000 ")"
        -printf "." -exec chmod go-w "{}" + | complete)

    let changed = $run.stdout | str length
    if $changed > 0 { log-note $"($changed) world-writable files and dirs in ($nu.home-dir) are go-w now" }
    if $run.exit_code != 0 { log-warn $"some of ($nu.home-dir) went unchecked: ($run.stderr | lines | first 3 | str join '; ')" }
}
