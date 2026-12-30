#!/usr/bin/env -S nu --no-config-file

use std/assert
use mod.nu [HOOKS OVERRIDES TUNABLES hook-text modes-wrong override-text profile-built tunables]
use scripts/profile-flags.nu [ETC MARKER OWN_SUFFIX SOURCE upstream-files]
use ../xdg/mod.nu [options]

const HERE = path self .
# each profile parses from its own file: a few at a time, the parser is cpu bound and the desktop stays usable
const PARSE_THREADS = 8
const ENFORCED = [
    firefox chromium qutebrowser lynx cha thunderbird discord signal-desktop telegram-desktop element-desktop hexchat
    zapzap protonmail wireshark spotify mpv zathura sioyek okular bookokrat libreoffice onlyoffice feh nsxiv obsidian
    zotero localsend-app qbittorrent ouch 7z unrar unzip tar magick pdftoppm ffmpeg ffprobe handbrake
    blender-mcp obs-mcp child-open child-open-any child-open-browsers child-open-strict
]
# profiles their own package ships and loads (curl, gs, tshark, avahi-daemon and dnsmasq are apparmor's own, the last two
# included as their usr.sbin.* file name), not apparmor.d: a local/ drop-in extends them, their mode stays the package's
const PACKAGE_PROFILES = [torbrowser.Browser.firefox torbrowser.Tor.tor curl gs tshark usr.sbin.avahi-daemon usr.sbin.dnsmasq]
# rules others rely on: discord's voice plugin renames its command file to .reading, herdr-open and tms run a project's
# create script, the lab tokens mount; firefox and chromium open through child-open-strict, never child-open-any;
# chromium reads its stacked crashpad child, as a deny of it is audited anyway
const REQUIRED_RULES = {
    local/discord: ["owner @{run}/user/@{uid}/quickshell-discord-cmd{,.reading} rw,"]
    abstractions/deny-exec-later: [
        "deny @{HOME}/**/.herdr-create wl," "deny @{user_state_dirs}/herdr/{,**} wl," "deny @{HOME}/**/.tms-create wl,"
    ]
    abstractions/deny-sensitive-home: ["deny /mnt/labtokens/{,**} mrwkl,"]
    local/firefox: ["priority=1 @{open_path} rpx -> child-open-strict,"]
    local/chromium: ["priority=1 @{bin}/xdg-open px -> child-open-strict," "ptrace read peer=chromium//&chromium//crashpad_handler,"]
}
# the opener firefox and chromium use, and the xdg options whose first handler it must reach
const STRICT_OPENER = "child-open-strict"
const OPENED = [file_manager pdf_viewer image_viewer media_player]
const CORE = path self ../../core
# the checkout is @{DOTFILES}, defined once in the tunables
const REPO_PATH = "projects/arch-dotfiles"

def basenames [dir: string]: nothing -> list<string> {
    let names = ls $dir | get name | path basename
    assert ($names | is-not-empty) $"($dir) is empty, every check over it would pass"
    $names
}

def rows-check [rows: table]: nothing -> list<string> {
    assert equal ($ENFORCED | uniq | length) ($ENFORCED | length) "ENFORCED names a profile twice"
    let own = basenames config/profiles

    let malformed = $rows | each {|r|
        let mode = $r.mode | split row "," | first
        [
            (if $r.extra != "" or $mode not-in [enforce complain] {
                $"profiles.conf: bad row '($r.name) ($r.mode) ($r.extra)'"
            })
            (if ($r.mode | str contains ",") and $r.name in $own {
                $"profiles/($r.name): flags belong in its header, not profiles.conf"
            })
        ]
    } | flatten | compact

    let twice = $rows | get name | uniq --repeated
    let loose = $ENFORCED
        | where {|n| ($rows | where name == $n | get mode | each { split row "," | first }) != [enforce] }
    let listed_twice = if ($twice | is-empty) { [] } else { [$"profiles.conf lists twice: ($twice | str join ' ')"] }

    $malformed ++ $listed_twice ++ ($loose | each { $"($in) is not enforced in profiles.conf" })
}

def own-check [rows: table]: nothing -> list<string> {
    assert ($PACKAGE_PROFILES | all { $in not-in $rows.name }) "a package's own profile is in profiles.conf, whose mode apparmor.d sets"
    let unlisted = basenames config/profiles | append ($OVERRIDES | columns) | where $it not-in $rows.name
        | each { $"($in) is an own profile but not in profiles.conf" }

    let profiles = basenames config/profiles | each {|name|
        let lines = open --raw $"config/profiles/($name)" | lines

        [
            (if ($lines | first) != $MARKER { $"profiles/($name) lacks the marker line" })
            # any attachment: 7z spells its paths out, apparmor 4.1.8 never attaches its @{bin}/@{lib} expansion
            (if not ($lines | any {|l| ($l | str starts-with $"profile ($name) ") and ($l | str contains " flags=(") }) {
                $"profiles/($name) has no 'profile ($name) ... flags=\(' line"
            })
        ]
    }

    let locals = basenames config/local | where $it not-in ($rows.name ++ $PACKAGE_PROFILES)
        | each { $"local/($in) extends no profile of profiles.conf" }
    assert equal ($profiles | length) (basenames config/profiles | length) "a profile file went unchecked"

    $unlisted ++ ($profiles | flatten | compact) ++ $locals
}

def parse-ok [file: path, work: path, etc: path]: nothing -> bool {
    assert ($work | path join $TUNABLES | path exists) $"($work) has no tunables of ours, the installed ones would answer"
    assert ($file | path exists) $"no ($file) to parse"
    # no parser.conf: its write-cache outranks --skip-cache and warns on every profile without root
    let run = do {
        (^apparmor_parser --config-file /dev/null --skip-kernel-load --skip-cache --base $etc -I $work -I $etc
            --features-file ($etc | path join abi 4.0) $file)
    } | complete

    print --stderr --no-newline $run.stderr

    # a name with a disable/ link is skipped with exit 0, never parsed
    $run.exit_code == 0 and not ($run.stderr | str contains "Skipping profile")
}

def compile-check [rows: table, source: path, etc: path]: nothing -> list<string> {
    let upstream = upstream-files $source | path basename
    assert ($upstream | is-not-empty) $"($source) holds no profile"
    let own = basenames config/profiles

    let names = $rows | get name | each {|n|
        if $n in $own {
            if $n in $upstream { $"apparmor.d now ships ($n), drop profiles/($n)" }
        } else if $n not-in $upstream { $"apparmor.d has no profile named ($n)" }
    } | compact

    let work = mktemp -d
    mkdir ($work | path join abstractions dotfiles) ($work | path join local)

    # the repo's tunables, not the installed ones: -I $work shadows the whole tunables tree
    cp -r ($etc | path join tunables) $work
    tunables | save --force ($work | path join $TUNABLES)
    glob config/abstractions/* | each { cp $in ($work | path join abstractions dotfiles) } | ignore
    glob config/local/* | each { cp $in ($work | path join local) } | ignore

    $HOOKS | items {|hook, name|
        let file = $work | path join $hook
        mkdir ($file | path dirname)
        hook-text $name | save $file
    } | ignore

    assert equal (basenames ($work | path join local)) (basenames config/local) "a local drop-in did not reach the scratch tree"
    let overrides = $OVERRIDES | columns
    # installed names, as the bare one has a disable/ link beside a stock stub; all written before any parse, or mangled
    let upstream = upstream-files $source

    let files = $own ++ $overrides | each {|n|
        let file = $work | path join $"($n)($OWN_SUFFIX)"

        if $n in $overrides { override-text $n $upstream | save $file } else { cp $"config/profiles/($n)" $file }

        {name: $n, file: $file}
    }
    assert equal ($files.file | uniq | length) (($own | length) + ($overrides | length)) "two profiles share a scratch file"
    assert ($files | all {|f| open --raw $f.file | str contains $"profile ($f.name) " }) "a scratch file holds another profile"

    let profiles = $files | par-each --keep-order --threads $PARSE_THREADS {|f|
        if not (parse-ok $f.file $work $etc) { $"profile ($f.name) does not compile" }
    } | compact

    # an own profile already pulled in its local; apparmor.d deploys one replacing a stock profile as <name>.apparmor.d
    let locals = basenames config/local | where $it not-in ($own ++ $overrides) | par-each --keep-order --threads $PARSE_THREADS {|n|
        let target = [$"($n).apparmor.d" $n] | each {|f| $etc | path join $f }
            | where ($it | path exists) and ($it | path expand | path type) == file | get --optional 0

        if $target == null {
            print --stderr $"apparmor.test: skipped local/($n): no ($n) profile in ($etc)"
        } else if not (parse-ok $target $work $etc) {
            $"($target | path basename) does not compile with local/($n)"
        }
    } | compact

    rm -rf $work
    $names ++ $profiles ++ $locals
}

def required-check []: nothing -> list<string> {
    $REQUIRED_RULES | items {|file, rules|
        assert ($rules | is-not-empty) $"($file) requires nothing"
        assert ($rules | all { str ends-with "," }) $"($file): a required rule is no whole rule"
        let have = open --raw ("config" | path join $file) | lines | str trim
        $rules | where $it not-in $have | each {|r| $"($file) lacks '($r)'" }
    } | flatten
}

# a pdf, image, video or folder opened from the browser still reaches its default handler, each by name or a
# tunable's names; any broader exec rule (@{bin}/**) would run unprofiled binaries
def opener-check [source: path, etc: path]: nothing -> list<string> {
    let upstream = upstream-files $source | where ($it | path basename) == $STRICT_OPENER
    assert equal ($upstream | length) 1 $"apparmor.d ships ($upstream | length) ($STRICT_OPENER)"
    let rules = $upstream ++ [$"config/local/($STRICT_OPENER)" config/abstractions/xdg-open]
        | each { open --raw $in | lines } | flatten | str trim
        | where { $in =~ '^@\{' and $in =~ '\s[pP]u?x,$' }
    assert ($rules | is-not-empty) $"no exec rule read for ($STRICT_OPENER)"
    let desktop = $etc | path join tunables multiarch.d path desktop
    let names = if ($desktop | path exists) {
        open --raw $desktop | parse --regex '(?m)^@\{(?<var>\w+)_names\} = (?<names>.+)$'
        | each {|t| {var: $"@{($t.var)_path}", names: ($t.names | split row " ")} }
    } else { [] }
    let reaches = {|bin|
        let own = '^@\{bin\}/(\{[^}]*\b)?' + $bin + '\b'
        let tunable = $names | where $bin in $it.names | get var
        $rules | any {|r| $r =~ $own or ($tunable | any {|v| $r | str starts-with $v }) }
    }

    let broad = $rules | where { $in =~ '\*\*' } | each { $"($STRICT_OPENER) runs anything: ($in)" }
    let missing = $OPENED | each {|option|
        let bin = $options | get $option | get default | first | str replace --regex '\.desktop$' '' | split row "." | last
        if not (do $reaches $bin) { $"($STRICT_OPENER) cannot open ($bin), the default ($option)" }
    } | compact
    $broad ++ $missing
}

# what core rc files source later (zshrc, tmux.conf, config.nu's cache and wal dirs), closed against write and link
def sourced-check []: nothing -> list<string> {
    let rc = {|file| open --raw ($CORE | path join $file) }
    let zshrc = do $rc zsh/config/zshrc
    let tmux = do $rc tmux/config/tmux.conf

    let dirs = {
        user_cache_dirs: (
            ($zshrc | parse --regex '\{XDG_CACHE_HOME:-[^}]+\}/(?<dir>[^/\s"]+)' | get dir)
            ++ ($tmux | parse --regex '@CACHE@/(?<dir>[^/\s]+)' | get dir)
            ++ [nushell] ++ (do $rc nushell/config/config.nu | parse --regex 'path dirname \| path join (?<dir>\S+)' | get dir)
        )
        user_config_dirs: (
            ($zshrc | parse --regex '\{XDG_CONFIG_HOME:-[^}]+\}/(?<dir>[^/\s"]+)' | get dir)
            ++ ($tmux | parse --regex 'run-shell ~/\.config/(?<dir>[^/\s]+)/' | get dir)
        )
        user_share_dirs: ($zshrc | parse --regex '\{XDG_DATA_HOME:-[^}]+\}/(?<dir>[^\s")]+)' | get dir)
        HOME: ($zshrc | parse --regex 'source ~/(?<dir>\S+)/[^/\s]+' | get dir)
    }
    # a pattern the rc files outgrew finds nothing and passes
    assert ($dirs.user_cache_dirs | is-not-empty) "no cache dir found in core's rc files"
    assert ($dirs.user_config_dirs | is-not-empty) "no config dir found in core's rc files"

    let rules = [config/abstractions/deny-exec-later config/abstractions/file-tool] | each { open --raw $in | lines } | flatten | str trim

    $dirs | items {|tunable, sourced|
        let closed = $rules | parse --regex ('^deny @\{' + $tunable + '\}/\{?(?<dirs>[^{}]+?)\}?/\{,\*\*\} wl,$')
            | get dirs | each { split row "," } | flatten

        $sourced | uniq | where $it not-in $closed
            | each { $"no wl deny closes @{($tunable)}/($in), which core rc files source" }
    } | flatten
}

def repo-path-check []: nothing -> list<string> {
    let files = glob "config/{abstractions,local,profiles}/*"
    assert ($files | is-not-empty) "no profile text to search"
    $files | each {|f|
        if (open --raw $f | str contains $REPO_PATH) {
            $"($f | path relative-to $HERE) spells ($REPO_PATH), use @{DOTFILES}"
        }
    } | compact
}

# load's check: a stock stub aa-install left (program absent) is not a wrong mode, a built profile in the wrong one is
def built-check []: nothing -> list<string> {
    let etc = mktemp --directory
    assert (which chromium-absent-x | is-empty) "chromium-absent-x is installed, so its stub counts"
    assert (which nu | is-not-empty) "nu is not on PATH, so its stub would not count"

    # skipped: a stub whose program is absent; still counted: a built .apparmor.d, own-x's stub, an installed program's
    'profile chromium-absent-x /x flags=(unconfined) {}' | save $"($etc)/chromium-absent-x"
    'profile signal-desktop /x flags=(unconfined) {}' | save $"($etc)/signal-desktop"
    'profile signal-desktop /x {}' | save $"($etc)/signal-desktop.apparmor.d"
    'profile feh /usr/bin/feh {}' | save $"($etc)/feh"
    'profile own-x /x flags=(unconfined) {}' | save $"($etc)/own-x"
    'profile nu /usr/bin/nu flags=(unconfined) {}' | save $"($etc)/nu"

    let names = [chromium-absent-x signal-desktop feh own-x nu]
    assert ($names | all {|n| $etc | path join $n | path exists }) "a stub was not written, an absent one counts as built"
    let built = $names | where {|n| profile-built $n $etc --own [own-x] }

    rm --recursive --force $etc
    let modes = $names | each {|n| {$n: enforce} } | into record
    let loaded = {
        chromium-absent-x: unconfined, signal-desktop: unconfined, feh: enforce, own-x: unconfined, nu: unconfined
    }
    let wrong = modes-wrong $modes $built $loaded | get name | sort

    if $wrong == [nu own-x signal-desktop] { [] } else {
        [$"load check: wrong modes ($wrong | to nuon), want nu own-x signal-desktop \(built ($built | to nuon)\)"]
    }
}

def main []: nothing -> nothing {
    cd $HERE
    let source = $env.APPARMOR_D_SRC? | default $SOURCE
    let etc = $env.APPARMOR_ETC? | default $ETC

    let rows = open --raw config/profiles.conf | lines | where { $in =~ '^[^#]' and ($in | str trim) != "" }
        | parse --regex '^(?<name>\S+)\s*(?<mode>\S*)\s*(?<extra>.*)$'
    assert ($rows | is-not-empty) "profiles.conf lists no profile"
    assert ($HERE | path join mod.nu | path exists) $"($HERE) is not the module"

    let compilable = (
        ($source | path exists) and ($etc | path join abstractions base-strict | path exists)
        and (which apparmor_parser | is-not-empty)
    )

    let compiled = if $compilable { (compile-check $rows $source $etc) ++ (opener-check $source $etc) } else {
        let needs = $"($source), ($etc)/abstractions/base-strict and apparmor_parser"
        print --stderr $"apparmor.test: skipped compiling: needs ($needs)"

        []
    }

    let failures = [
        (rows-check $rows) (own-check $rows) (required-check) (sourced-check) (repo-path-check) (built-check) $compiled
    ] | flatten

    for f in $failures { print --stderr $"apparmor.test: ($f)" }
    if ($failures | is-not-empty) { exit 1 }
}
