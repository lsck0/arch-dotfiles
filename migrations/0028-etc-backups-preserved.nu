# The one-time copies base/boot, base/hardware and base/pam kept beside their originals in /etc go under preserved/,
# named as preserve-aside names them, so preserve-once finds them and makes no second copy. pam's system-auth
# .pre-homed.bak stays: base/pam restores it when homed is turned on.
export const layer = "system"
use log.nu [log-note]
use preserve.nu [preserve-dir]
use state.nu [dir-create]

const STAMP_FORMAT = "%Y%m%d%H%M%S"
const SUFFIXES = [".arch-dotfiles-backup" ".pre-dotfiles" ".pre-auth.bak"]
const DIRS = [/etc /etc/kernel /etc/mkinitcpio.d /etc/pam.d]

export def up []: nothing -> nothing {
    let files = $DIRS | where ($it | path exists) | each {|dir| ls --all --full-paths $dir | where type == file | get name }

    for backup in ($files | flatten) {
        let suffix = $SUFFIXES | where {|s| $backup | str ends-with $s } | get --optional 0
        if $suffix == null { continue }

        let original = $backup | str substring 0..<(($backup | str length) - ($suffix | str length))
        let dest = $"(preserve-dir)($original).(ls $backup | get 0.modified | format date $STAMP_FORMAT)"
        dir-create ($dest | path dirname)
        ^mv -n $backup $dest
        if ($backup | path exists) { error make {msg: $"($backup): ($dest) already exists, left in place"} }
        log-note $"($backup) moved to ($dest)"
    }
}
