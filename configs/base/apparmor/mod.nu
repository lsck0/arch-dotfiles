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
}

export def hook-text [name: string]: nothing -> string { $"  include <abstractions/dotfiles/($name)>\n" }

def rows [file: path]: nothing -> table {
    if not ($file | path exists) { return [] }

    open --raw $file | lines | where {|l| not ($l | str starts-with "#") and ($l | str trim) != "" }
    | parse --regex '^(?<name>\S+)\s+(?<flags>\S+)'
}

def own []: nothing -> list<string> {
    ls config/profiles | get name | path basename | append ($OVERRIDES | columns) | sort
}

def modes []: nothing -> record {
    rows config/profiles.conf | append (rows $MANUAL_FLAGS)
    | reduce --fold {} {|r, acc| $acc | upsert $r.name ($r.flags | split row "," | first) }
}

# Lowercase xdg dirs for apparmor.d; @{DOTFILES} is one literal for every user, so the system layer reads no user facts.
export def tunables []: nothing -> string {
    open --raw $USER_DIRS | lines | parse --regex '^(?<var>XDG_[A-Z]+_DIR)="\$HOME/(?<dir>.*)"$'
    | each { $'@{($in.var)}+="($in.dir)"' }
    | append ['@{XDG_SYNC_DIR}+="sync"' '@{DOTFILES}=@{HOME}/projects/arch-dotfiles'] | to text
}

# apparmor.d's profile with only its attachment replaced.
# files: upstream-files of apparmor.d's source, walked once for every override
export def override-text [name: string, files: list<path>]: nothing -> string {
    let upstream = $files | where ($it | path basename) == $name | get --optional 0

    if $upstream == null { error make {msg: $"apparmor: apparmor.d no longer ships ($name), drop it from OVERRIDES"} }

    let text = open --raw $upstream
    let line = '(?m)^profile ' + $name + ' \S+'

    if $text !~ $line { error make {msg: $"apparmor: ($upstream) has no 'profile ($name) <attachment>' line"} }

    $"($MARKER)\n($text | str replace --regex $line $'profile ($name) ($OVERRIDES | get $name)')"
}

# The package's parser.conf (its .pacnew when an upgrade left one) with PARSER_LINES at the end; null without either.
def parser-text []: nothing -> any {
    let base = [$PARSER_PACNEW $PARSER_CONF] | where ($it | path exists) | get --optional 0
    if $base == null { return null }
    let stock = open --raw $base | lines | where $it not-in $PARSER_LINES | str join "\n" | str trim --right
    $"($stock)\n($PARSER_LINES | to text)"
}

# --generated: aa rewrites the mode in place, so a drift check would keep a stale body after the source changes.
def own-profile [name: string, text: string, mode: any]: nothing -> record {
    file-text ($ETC | path join $"($name)($OWN_SUFFIX)") ($text | text-mode ($mode | default enforce)) --generated
}

export def system [cfg: record] {
    let upstream = rows config/profiles.conf | where name not-in (own)
    let parser = parser-text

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
    mkdir $EARLY_POLICY
    # merged once the declared parser.conf is what the pacnew gives
    if ($PARSER_PACNEW | path exists) and (open --raw $PARSER_CONF) == (parser-text) { rm $PARSER_PACNEW }

    let built = if not (command-exists aa-install) { null } else { ^aa-install --install --no-reload | complete }

    # Own profile is the only source: drop apparmor.d's build, keep the stock unconfined stub disabled where one ships.
    let own = own
    mkdir ($ETC | path join disable)

    for name in $own {
        rm --force ($ETC | path join $"($name).apparmor.d")
        let link = $ETC | path join disable $name
        if ($ETC | path join $name | path exists) { ^ln -sfn $"../($name)" $link } else { rm --force $link }
    }

    # A disable/ link stays when <name>.apparmor.d replaces the stock stub (aa-install overwrite.d).
    for name in (modes | items {|name, mode| if $mode == enforce and $name not-in $own { $name }} | compact) {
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
    $modes | items {|name, want| {name: $name, want: $want, have: ($loaded | get --optional $name)} }
    | where {|p| $p.name in $built and $p.have != $p.want }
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
    let wrong = modes-wrong $modes $built $loaded

    if ($wrong | is-not-empty) {
        let lines = $wrong | each { $"apparmor: ($in.name) is ($in.have | default 'not loaded'), expected ($in.want)" }

        error make {msg: ($lines | str join "\n")}
    }
}

export def link [cfg: record] {
    link-commands scripts/aa.nu
}
