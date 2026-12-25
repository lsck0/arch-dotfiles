use std/assert
use module.nu *
use ../task/mod.nu [UDA]

export const meta = {
    deps: [programming/task]
    inputs: [/usr/bin/bugwarrior ~/.local/state/bugwarrior ~/.config/task/taskrc]
    # -git: the 2.1.0 release needs python-lockfile, gone from the repos and the AUR; HEAD uses python-filelock
    owner_packages: {pacman: [bugwarrior-git]}
}

const CONFIG_DIR = ".config/bugwarrior"
const LOG_DIR = ".local/state/bugwarrior"
const TASKRC = ($nu.home-dir | path join .config task taskrc)
const UDA_CACHE = "bugwarrior-uda"

# `bugwarrior uda` starts python on every evaluation: its output kept by the config's hash and the installed version.
def uda-render [config: path]: nothing -> string {
    let settings = open $config
    assert equal ($settings.general.taskrc | path expand) $TASKRC "bugwarrior: its config names another taskrc"
    (assert ($settings.general.log_file | path expand | str contains $LOG_DIR)
        $"bugwarrior: it logs to ($settings.general.log_file), not into ($LOG_DIR)")
    let key = $"(open --raw $config | hash sha256) (package-version bugwarrior-git)" | hash sha256
    let dir = xdg cache $UDA_CACHE
    let cached = $dir | path join $"($key).taskrc"

    if ($cached | path exists) { return (open --raw $cached) }
    let text = with-env {BUGWARRIORRC: $config} { ^bugwarrior uda }
    mkdir $dir
    glob ($dir | path join "*.taskrc") | each { rm --force $in } | ignore
    $text | save --force $cached

    $text
}

export def link [cfg: record] {
    # taskrc includes uda.taskrc and refuses a missing include: an empty one until the UDAs can be generated, the live
    # one kept while locked, so the tasks bugwarrior pulled keep their fields
    if not (owner-unlocked) {
        if (profile-has secrets) { log-warn "bugwarrior: secrets locked, owner config not rolled out" }
        return [(file-text $UDA (if ($UDA | path exists) { open --raw $UDA } else { "" }))]
    }

    let dir = $nu.home-dir | path join $CONFIG_DIR
    let log = $nu.home-dir | path join $LOG_DIR
    assert equal ($UDA | path dirname) $dir "bugwarrior: taskrc includes the UDAs from another dir"
    assert ($"~/($LOG_DIR)" in $meta.inputs) $"bugwarrior: ($LOG_DIR) appearing never re-plans the UDAs"

    [
        (file-copy config/bugwarrior.toml ($dir | path join bugwarrior.toml))
        (exec bugwarrior-log-dir [mkdir -p $log] --creates $log)
        # `bugwarrior uda` opens the log file and the taskrc while planning; keep the empty placeholder until both exist
        (if not (command-exists bugwarrior) or not ($log | path exists) or not ($TASKRC | path exists) {
            file-text $UDA ""
        } else {
            file-text $UDA $"(uda-render ($env.PWD | path join config bugwarrior.toml))\n"
        })
    ]
}
