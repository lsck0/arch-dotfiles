use std/assert
use module.nu *
export use ../boot/scripts/boot.nu [cmdline-set]
use scripts/profile-flags.nu [BASELINE_FLAGS ETC MANUAL_FLAGS MARKER OWN_SUFFIX SOURCE text-mode upstream-files]

export const meta = {
    packages: {native: [apparmor apparmor.d]}, volatile: true, native_only: [system]
    # build's links disabling the stock stub an own profile replaces
    writes: [/etc/apparmor.d/disable]
}

const PARSER_CONF = "/etc/apparmor/parser.conf"
# pacman leaves a new default here since parser.conf is changed: the next run takes it as the base and drops it
const PARSER_PACNEW = $"($PARSER_CONF).pacnew"
const SYSCTL = "/etc/sysctl.d/99-apparmor.conf"
const EARLY_POLICY = "/etc/apparmor/earlypolicy"
const APPARMOR_ENABLED = "/sys/module/apparmor/parameters/enabled"
const PARSER_LINES = [write-cache $"cache-loc ($EARLY_POLICY)/" Optimize=compress-fast]
# the kernel's CONFIG_LSM default with apparmor before bpf
const LSM = "lsm=landlock,lockdown,yama,integrity,apparmor,bpf"
const USER_DIRS = "../xdg/config/user-dirs.dirs"
# under the xdg-user-dirs.d chain that tunables/global includes, so every profile sees it before its abstractions
export const TUNABLES = "tunables/xdg-user-dirs.d/apparmor.d.d/dotfiles"
# apparmor.d profiles whose /{{,usr/}...} attachment apparmor 4.1.8 never attaches, reinstalled with a plain /usr one
export const OVERRIDES = {
    # chromium's px into it found no profile: "profile transition not found" on every native messaging start
    browserpass: "/usr/bin/browserpass"
    firefox: "/usr/{bin/firefox,lib/firefox/firefox}"
    libreoffice: "/usr/lib/libreoffice/program/soffice"
    thunderbird: "/usr/{bin/thunderbird,lib/thunderbird/thunderbird}"
}
# apparmor.d's include-if-exists dirs inside its own profiles, each given one of our abstractions
export const HOOKS = {
    "abstractions/common/chromium.d/dotfiles-qtwebengine": qtwebengine
    "abstractions/app/firefox_crashhelper.d/dotfiles": firefox-crashhelper
    "abstractions/X-strict.d/dotfiles": x11-ly
}

export def hook-text [name: string]: nothing -> string {
    assert ($name in ($HOOKS | values)) $"hook-text: no hook of HOOKS takes ($name)"
    $"  include <abstractions/dotfiles/($name)>\n"
}

def rows [file: path]: nothing -> table {
    if not ($file | path exists) { return [] }

    open --raw $file | lines | where {|l| not ($l | str starts-with "#") and ($l | str trim) != "" }
    | parse --regex '^(?<name>\S+)\s+(?<flags>\S+)'
}

def own []: nothing -> list<string> {
    let names = ls config/profiles | get name | path basename | append ($OVERRIDES | columns) | sort
    assert equal ($names | uniq) $names "own: a profile is both a file here and an override, two sources for one target"
    assert ("" not-in $names) "own: a profile without a name"
    $names
}

def modes []: nothing -> record {
    let baseline = rows config/profiles.conf
    let unlisted = own | where $it not-in $baseline.name
    assert ($unlisted | is-empty) $"modes: own profiles without a mode in profiles.conf: ($unlisted | str join ' ')"
    let first = $baseline.flags | each { split row "," | first } | uniq
    assert ($first | all { $in in [enforce complain] }) $"modes: profiles.conf sets ($first | str join ' ')"

    $baseline | append (rows $MANUAL_FLAGS)
    | reduce --fold {} {|r, acc| $acc | upsert $r.name ($r.flags | split row "," | first) }
}

# Lowercase xdg dirs for apparmor.d; @{DOTFILES} is one literal for every user, so the system layer reads no user facts.
export def tunables []: nothing -> string {
    let dirs = open --raw $USER_DIRS | lines | parse --regex '^(?<var>XDG_[A-Z]+_DIR)="\$HOME/(?<dir>.*)"$'
    assert equal ($dirs | length) (open --raw $USER_DIRS | lines | where $it =~ '\$HOME' | length) $"tunables: a home dir of ($USER_DIRS) went unread"
    assert ($dirs | is-not-empty) $"tunables: ($USER_DIRS) names no home dir"
    # "" is $HOME itself: every rule on that dir would open the whole home
    assert ("" not-in $dirs.dir) "tunables: an xdg dir is the home itself"

    $dirs | each { $'@{($in.var)}+="($in.dir)"' }
    | append ['@{XDG_SYNC_DIR}+="sync"' '@{DOTFILES}=@{HOME}/projects/arch-dotfiles'] | to text
}

# apparmor.d's profile with only its attachment replaced.
# files: upstream-files of apparmor.d's source, walked once for every override
export def override-text [name: string, files: list<path>]: nothing -> string {
    assert ($name in $OVERRIDES) $"override-text: ($name) is no override"
    let attachment = $OVERRIDES | get $name
    assert ($attachment | str starts-with "/usr/") $"override-text: ($name) attaches to ($attachment), the spelling an override exists to avoid"
    let upstream = $files | where ($it | path basename) == $name | get --optional 0

    if $upstream == null { error make {msg: $"apparmor: apparmor.d no longer ships ($name), drop it from OVERRIDES"} }

    let text = open --raw $upstream
    let line = '(?m)^profile ' + $name + ' \S+'

    if $text !~ $line { error make {msg: $"apparmor: ($upstream) has no 'profile ($name) <attachment>' line"} }

    $"($MARKER)\n($text | str replace --regex $line $'profile ($name) ($attachment)')"
}

# The package's parser.conf (its .pacnew when an upgrade left one) with PARSER_LINES at the end; null without either.
def parser-text []: nothing -> any {
    let base = [$PARSER_PACNEW $PARSER_CONF] | where ($it | path exists) | get --optional 0
    if $base == null { return null }
    assert equal ($PARSER_LINES | uniq) $PARSER_LINES "parser-text: a parser option twice"
    let stock = open --raw $base | lines | where $it not-in $PARSER_LINES | str join "\n" | str trim --right
    $"($stock)\n($PARSER_LINES | to text)"
}

# --generated: aa rewrites the mode in place, so a drift check would keep a stale body after the source changes.
def own-profile [name: string, text: string, mode: any]: nothing -> record {
    # aa knows an own profile by its first line, and rewrites the mode on the profile line
    assert ($text | str starts-with $"($MARKER)\n") $"own-profile: ($name) lacks the marker line"
    assert ($text =~ ('(?m)^profile ' + $name + ' ')) $"own-profile: ($name)'s text opens another profile"
    file-text ($ETC | path join $"($name)($OWN_SUFFIX)") ($text | text-mode ($mode | default enforce)) --generated
}

export def system [cfg: record] {
    let upstream = rows config/profiles.conf | where name not-in (own)
    let parser = parser-text
    let twice = $upstream | get name | uniq --repeated
    assert ($twice | is-empty) $"apparmor: profiles.conf lists twice: ($twice | str join ' ')"
    let abstractions = glob config/abstractions/* | path basename
    assert ($HOOKS | values | all { $in in $abstractions }) "apparmor: a hook includes an abstraction config/ does not hold"
    assert ($HOOKS | columns | all { str starts-with "abstractions/" }) "apparmor: a hook leaves the abstractions"

    [
        (step cmdline-set $LSM)
        (unit-enable apparmor.service)
        (file-copy config/sysctl-apparmor.conf $SYSCTL --then [/usr/lib/systemd/systemd-sysctl $SYSCTL])
        (file-copy config/modes /etc/apparmor/modes)
        (file-text $BASELINE_FLAGS ($upstream | each { $"($in.name) ($in.flags)" } | to text))
        (file-text /etc/apparmor/include.d/dotfiles.conf ($upstream.name | to text))
        # an own profile replaces apparmor.d's of the same name: aa-install must not build its own
        (file-text /etc/apparmor/ignore.d/dotfiles.conf (own | to text))
        (file-text ($ETC | path join $TUNABLES) (tunables))
        (if $parser != null { file-text $PARSER_CONF $parser })
        (step build)
    # base-strict is aa-install's output: gating on it alone would leave a fresh machine's first run without ours
    ] ++ (if not ($"($ETC)/abstractions/base-strict" | path exists) and not (command-exists aa-install) {
        []
    } else {
        let modes = modes
        let shipped = upstream-files $SOURCE

        [
            (files-into $"($ETC)/abstractions/dotfiles" ...(glob config/abstractions/*))
            (files-into $"($ETC)/local" ...(glob config/local/*))
            ($HOOKS | items {|hook, name| file-text ($ETC | path join $hook) (hook-text $name) })
            (glob config/profiles/* | each {|p|
                let name = $p | path basename
                own-profile $name (open --raw $p) ($modes | get --optional $name)
            })
            ($OVERRIDES | columns | each {|n| own-profile $n (override-text $n $shipped) ($modes | get --optional $n) })
        ]
    }) ++ [(step load)]
}

# Runs aa-install before the own profiles are written, since it removes what it built earlier.
export def build []: nothing -> nothing {
    let own = own
    let modes = modes
    # each name is joined to a path rm --force gets
    assert ($own | all { $in !~ '/' }) $"build: an own profile's name is a path: ($own | str join ' ')"
    assert ($own | is-not-empty) "build: no own profile, the cleanup below would keep every stale stub"

    mkdir $EARLY_POLICY
    # merged once the declared parser.conf is what the pacnew gives
    if ($PARSER_PACNEW | path exists) and (open --raw $PARSER_CONF) == (parser-text) { rm $PARSER_PACNEW }

    let built = if not (command-exists aa-install) { null } else { ^aa-install --install --no-reload | complete }

    # Own profile is the only source: drop apparmor.d's build, keep the stock unconfined stub disabled where one ships.
    mkdir ($ETC | path join disable)

    for name in $own {
        rm --force ($ETC | path join $"($name).apparmor.d")
        let link = $ETC | path join disable $name
        if ($ETC | path join $name | path exists) { ^ln -sfn $"../($name)" $link } else { rm --force $link }
    }

    # A disable/ link stays when <name>.apparmor.d replaces the stock stub (aa-install overwrite.d).
    for name in ($modes | items {|name, mode| if $mode == enforce and $name not-in $own { $name }} | compact) {
        if not ($ETC | path join $"($name).apparmor.d" | path exists) { rm --force ($ETC | path join disable $name) }
    }

    # raised after the own profiles' cleanup, so a failed build still leaves those in place
    if $built != null and $built.exit_code != 0 {
        let why = $"($built.stdout)\n($built.stderr)" | str trim | lines | last 5 | str join "\n"

        if (file-trim $APPARMOR_ENABLED) != "Y" {
            print $why
            print "apparmor: aa-install failed while apparmor is not active in this kernel yet, retried on the next apply"
            exit $EXIT_PENDING
        }

        error make {msg: $"apparmor: aa-install --install failed, the profiles keep their last build:\n($why)"}
    }
}

# Whether name's profile must load in its mode: false only for the stock unconfined stub of an absent program.
export def profile-built [name: string, etc: path = $ETC, --own: list<string> = []]: nothing -> bool {
    assert ($name != "") "profile-built: no name, the check would be about the whole directory"
    assert ($etc | str starts-with "/") $"profile-built: ($etc) is relative"
    let stub = $etc | path join $name

    if $name in $own or not ($stub | path exists) or ($etc | path join $"($name).apparmor.d" | path exists) {
        return true
    }

    let text = open --raw $stub
    let stock = ($text =~ 'flags=\(unconfined\)') and not ($text | str contains $MARKER)
    not $stock or (command-exists $name)
}

# The profiles of built whose loaded mode is not the one modes wants.
export def modes-wrong [modes: record, built: list<string>, loaded: record]: nothing -> list<record> {
    let unknown = $built | where $it not-in $modes
    assert ($unknown | is-empty) $"modes-wrong: built without a mode, never checked: ($unknown | str join ' ')"
    let wrong = $modes | items {|name, want| {name: $name, want: $want, have: ($loaded | get --optional $name)} }
        | where {|p| $p.name in $built and $p.have != $p.want }
    assert (($wrong | length) <= ($built | length)) "modes-wrong: more wrong profiles than built ones"
    $wrong
}

export def load []: nothing -> nothing {
    if (file-trim $APPARMOR_ENABLED) != "Y" {
        print "apparmor: not active in this kernel yet, the profiles load on the next boot"
        return
    }

    if (^systemctl reload-or-restart apparmor.service | complete).exit_code != 0 {
        print "note: apparmor: reload failed, see journalctl -u apparmor"
    }

    let own = own
    let modes = modes

    let listed = if not (command-exists aa-install) { [] } else {
        let list = ^aa-install --list | complete

        if $list.exit_code != 0 { error make {msg: $"apparmor: aa-install --list failed:\n($list.stderr | str trim)"} }

        $list.stdout | lines
    }

    let deployed = $listed | append $own | each { path basename | str replace --regex '\.apparmor\.d$' "" }
    let loaded = open --raw /sys/kernel/security/apparmor/profiles | lines
        | parse --regex '^(?<name>\S+) \((?<mode>[^)]*)\)' | reduce --fold {} {|p, acc| $acc | upsert $p.name $p.mode }

    let built = $modes | columns | where {|n| $n in $deployed and (profile-built $n --own $own) }
    let unchecked = $own | where $it not-in $built
    assert ($unchecked | is-empty) $"load: own profiles escape the mode check: ($unchecked | str join ' ')"
    let wrong = modes-wrong $modes $built $loaded

    if ($wrong | is-not-empty) {
        let lines = $wrong | each { $"apparmor: ($in.name) is ($in.have | default 'not loaded'), expected ($in.want)" }

        error make {msg: ($lines | str join "\n")}
    }
}

export def link [cfg: record] {
    link-commands scripts/aa.nu
}
