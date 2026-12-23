# What tools left in $HOME before base/xdg's app-dirs.conf, desktop/ly, programming/nix and the others moved them: data
# goes where the new variable points, caches and empty dirs go. A target that already exists keeps both for a manual
# merge. dot's own links (nuclei-templates, .wordlists, .password-store, .debug, .zshrc) go with their declarations.
use log.nu [log-note log-warn]
use state.nu [home xdg state-dir]

const REPO = path self ..
const MOVES = [
    [name target];
    [.mix .local/share/mix] [.hex .local/share/hex] [.nimble .local/share/nimble] [.sbt .local/share/sbt]
    [.docker .config/docker]
]
# what of ~/.gradle is the user's own; the rest is daemon, wrapper and dependency caches
const GRADLE_OWN = [gradle.properties init.d init.gradle init.gradle.kts]
# home-relative, as base/xdg's RECLAIM row for ~/.debug's target was
const CACHES = [.kube/cache .sbt/boot .local/state/debug]
const DIRS_EMPTY = [.ansible .sshfs .kube .cmake .sbt .redhat]
const SKEL = "/etc/skel"
const SKEL_FILES = [.bashrc .bash_profile .bash_logout]
# python-olm's libolm build registered its throwaway build dir in cmake's user package registry
const CMAKE_OLM = ".cmake/packages/Olm"
const CLAUDE_TMP = '^(?<name>\.claude\.json\.tmp\.(?<pid>\d+)\..*)$'

def move [source: path, target: path]: nothing -> nothing {
    if ($source | path type) not-in [dir file] { return }
    if ($target | path exists) { log-warn $"($source): ($target) exists, both kept for a manual merge"; return }
    mkdir ($target | path dirname)
    mv $source $target
    log-note $"moved ($source) to ($target)"
}

def dir-empty-remove [dir: path]: nothing -> nothing {
    # -xdev: an sshfs mounted below ~/.sshfs would lose the remote's empty dirs
    if ($dir | path type) == dir { ^find $dir -xdev -depth -type d -empty -delete }
}

def gradle-move []: nothing -> nothing {
    let gradle = home .gradle
    if ($gradle | path type) != dir { return }
    for name in $GRADLE_OWN { move ($gradle | path join $name) (xdg data gradle $name) }
    # an own file whose target existed stays for the manual merge; only the caches go
    ls --all $gradle | where ($it.name | path basename) not-in $GRADLE_OWN | each { rm --recursive --force $in.name } | ignore
    ^rmdir --ignore-fail-on-non-empty $gradle
}

# The nix profile link nix keeps under XDG_STATE_HOME once use-xdg-base-directories is on, as the nix manual moves it.
def nix-profile-move []: nothing -> nothing {
    let legacy = home .nix-profile
    if ($legacy | path type) != symlink { return }
    let profile = xdg state nix profile

    if not ($profile | path exists --no-symlink) {
        mkdir ($profile | path dirname)
        mv $legacy $profile
    } else if (^realpath $legacy) == (^realpath $profile) {
        rm $legacy
    } else {
        log-warn $"($legacy) and ($profile) name different profiles; ($legacy) kept for a manual merge"
    }
}

# Modules gone from the repo whose last record owns nothing: state-write no longer leaves these.
def records-orphaned-remove []: nothing -> nothing {
    let root = state-dir | path join modules
    if not ($root | path exists) { return }

    let orphans = glob ($root | path join "**" "*.nuon") | where {|file|
        let id = $file | path dirname | path relative-to $root
        let group = $REPO | path join configs ($id | path split | first)
        let gone = ($group | path exists) and not ($REPO | path join configs $id mod.nu | path exists)
        $gone and ((try { open $file | get outputs } catch { [null] }) | is-empty)
    }

    $orphans | each { rm $in } | ignore
    ^find $root -mindepth 1 -depth -type d -empty -delete
    if ($orphans | is-not-empty) { log-note $"removed ($orphans | length) records of modules gone from the repo" }
}

export def up []: nothing -> nothing {
    rm --force (home ly-session.log)
    $CACHES | each { rm --recursive --force (home $in) } | ignore
    # copilot's own updater's versions; pacman's copilot runs its bundled one
    rm --recursive --force (xdg cache copilot pkg)
    rm --recursive --force (home $CMAKE_OLM)
    # a red hat editor extension's telemetry id, no extension left that reads it
    rm --force (home .redhat anonymousId)
    $DIRS_EMPTY | each { dir-empty-remove (home $in) } | ignore

    gradle-move
    $MOVES | each { move (home $in.name) (home $in.target) } | ignore

    # untouched copies of Arch's skeleton: zsh is the login shell and core/zsh its setup
    $SKEL_FILES | where {|f| (home $f | path exists) and ($SKEL | path join $f | path exists) }
    | where {|f| (^cmp --silent (home $f) ($SKEL | path join $f) | complete).exit_code == 0 }
    | each { rm (home $in) } | ignore

    # an interrupted write of ~/.claude.json leaves its temp copy; programming/claude's tmpfiles rule removes later ones
    ls --all $nu.home-dir | get name | path basename | parse --regex $CLAUDE_TMP
    | where { not ($"/proc/($in.pid)" | path exists) } | each { rm (home $in.name) } | ignore

    nix-profile-move
    records-orphaned-remove
}
