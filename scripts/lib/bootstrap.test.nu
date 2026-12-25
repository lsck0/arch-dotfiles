#!/usr/bin/env -S nu --no-config-file
# The install questions resolved and rendered against a throwaway repo, and walked against a scripted dialog.
use bootstrap.nu [
    bootstrap-profile-resolve bootstrap-platform-resolve answer-groups stage-marker-state pacman-conf-lsck0 pacman-conf-parallel
    timezone-known zram-config-render TUI_WIDTH answer-valid answer-invalid-text question-default questions-with-current
    meminfo-kib luks-pbkdf-memory-kib ram-short questions-walk questions-check layout-check answers-check SECURE_BOOT_MODES
]
use stage.nu [STAGE_ESP_RUNNING STAGE_ESP_STOPPED]
use platform.nu [platform-groups-all]
use std/assert

const QUESTIONS = path self bootstrap/questions.nuon
const REPO = path self ../..
const PACMAN_LSCK0 = ("[options]\nArchitecture = auto\n\n[lsck0]\nServer = https://mirror.example/lsck0\n\n"
    + "[core]\nInclude = /etc/pacman.d/mirrorlist\n")
const PACMAN_PLAIN = "[options]\nArchitecture = auto\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n"
# dialog's checklist inside a TUI_WIDTH box: its borders and margins, then "[ ] " before the tag
const CHECKLIST_FRAME = 12
const CHECKLIST_BOX = 4

const PROFILE_E = {invalid: "unknown profile '{value}'", options: [{value: "custom", label: "nothing personal"}]}
const PLATFORM_E = {invalid: "unknown machine '{value}'", invalid_wsl: "server is not for WSL", hidden: [vm server]}

def fixture []: nothing -> path {
    let repo = mktemp --directory --tmpdir bootstrap-test.XXXXXX
    mkdir ($repo | path join profiles) ($repo | path join platforms)
    {capabilities: [secrets]} | to nuon | save ($repo | path join profiles luca.nuon)
    {hostname: vm, groups: [base core]} | to nuon | save ($repo | path join platforms vm.nuon)
    for g in [base core desktop gaming programming secrets] { mkdir ($repo | path join configs $g) }

    $repo
}

def dies [closure: closure]: nothing -> bool {
    try { do $closure; false } catch { true }
}

def profile-cases [repo: path]: nothing -> nothing {
    assert equal (bootstrap-profile-resolve $repo $PROFILE_E custom) {profile: custom, profile_file: "", capabilities: []} "profile: custom"
    let luca = bootstrap-profile-resolve $repo $PROFILE_E luca
    assert equal $luca.profile luca "profile: luca name"
    assert equal $luca.profile_file ($repo | path join profiles luca.nuon) "profile: luca file"
    assert equal $luca.capabilities [secrets] "profile: luca capabilities"
    assert (dies {|| bootstrap-profile-resolve $repo $PROFILE_E nonexistent }) "profile: an unknown name must die"
}

def platform-cases [repo: path]: nothing -> nothing {
    with-env {BOOTSTRAP_SERVER: ""} {
        let custom = bootstrap-platform-resolve $repo $PLATFORM_E custom false
        assert equal $custom {platform: custom, generic: true, server: false} "platform: custom"
        let vm = bootstrap-platform-resolve $repo $PLATFORM_E vm false
        assert equal $vm {platform: vm, generic: false, server: false} "platform: a named platform"
        assert (dies {|| bootstrap-platform-resolve $repo $PLATFORM_E nonexistent false }) "platform: an unknown name must die"
    }

    with-env {BOOTSTRAP_SERVER: "1"} {
        let server = bootstrap-platform-resolve $repo $PLATFORM_E custom false
        assert equal $server {platform: server, generic: true, server: true} "platform: custom plus BOOTSTRAP_SERVER=1 becomes server"
        assert (dies {|| bootstrap-platform-resolve $repo $PLATFORM_E custom true }) "platform: server on wsl must die"
    }

    with-env {BOOTSTRAP_SERVER: "2"} {
        assert (dies {|| bootstrap-platform-resolve $repo $PLATFORM_E custom false }) "platform: a bad BOOTSTRAP_SERVER must die"
    }
}

# Unattended, the groups are the preset (fonts, absent here, dropped) unless BOOTSTRAP_GROUPS names them.
def groups-cases [repo: path]: nothing -> nothing {
    let e = open $QUESTIONS | get questions | where $it.id? == groups | first
    let c = {repo: $repo, server: false, groups: []}

    let cases = [
        [name env c wants];
        ["assume takes the preset" "" $c [base core desktop programming]]
        ["env names them" "gaming core" $c [base gaming core]]
        ["env repeats base" "base gaming" $c [base gaming]]
        ["server keeps its own" "gaming" ($c | merge {server: true, groups: [base core]}) [base core]]
    ]

    for t in $cases {
        let got = with-env {BOOTSTRAP_ASSUME_YES: "1", BOOTSTRAP_TUI: "", BOOTSTRAP_GROUPS: $t.env} { answer-groups $e $t.c }
        assert equal $got $t.wants $"groups ($t.name): got ($got | to nuon)"
    }

    let unknown = {|| with-env {BOOTSTRAP_ASSUME_YES: "1", BOOTSTRAP_GROUPS: "nonexistent"} { answer-groups $e $c } }
    assert (dies $unknown) "groups: an unknown group must die"
    # a question without its own invalid text falls back to the shared not_valid message
    let plain = $e | reject invalid

    let refused = try {
        with-env {BOOTSTRAP_ASSUME_YES: "1", BOOTSTRAP_GROUPS: "nonexistent"} { answer-groups $plain $c }
        ""
    } catch {|err| $err.msg }

    assert equal $refused "'nonexistent' is not valid." "groups: no invalid text must fall back to messages.not_valid"
    let universe = platform-groups-all $REPO
    let stale = $e.default | where $it not-in $universe

    assert ($stale | is-empty) $"groups: the preset names ($stale | str join ', '), which configs/ does not have"
    let tag = $e.options.value | each { str length } | math max
    let room = $TUI_WIDTH - $CHECKLIST_FRAME - $CHECKLIST_BOX - $tag - 1
    let cut = $e.options | where {|o| ($o.label | str length) > $room } | get value

    assert ($cut | is-empty) $"groups: the labels of ($cut | str join ', ') exceed ($room) characters, the checklist cuts them"
}

def marker-cases [repo: path]: nothing -> nothing {
    let marker = $repo | path join marker

    let cases = [
        [name content wants];
        ["no marker" null ""]
        ["armed" $"($STAGE_ESP_RUNNING)\n" running]
        ["stopped" $"($STAGE_ESP_STOPPED)\n" stopped]
        ["empty" "" running]
    ]

    for t in $cases {
        rm --force $marker
        if $t.content != null { $t.content | save $marker }
        let got = stage-marker-state $marker
        assert equal $got $t.wants $"marker ($t.name): got ($got | to nuon)"
    }
}

# The lab is probed only when [lsck0] is there; down, a machine off the lab drops the section, a homelab one dies.
def pacman-conf-cases []: nothing -> nothing {
    let unprobed = {|| error make {msg: "probed without an [lsck0] section"} }

    let cases = [
        [name conf homelab reachable wants];
        ["no section" $PACMAN_PLAIN false $unprobed $PACMAN_PLAIN]
        ["lab up" $PACMAN_LSCK0 false {|| true } $PACMAN_LSCK0]
        ["lab up, homelab" $PACMAN_LSCK0 true {|| true } $PACMAN_LSCK0]
        ["lab down" $PACMAN_LSCK0 false {|| false } $PACMAN_PLAIN]
    ]

    for t in $cases {
        let got = pacman-conf-lsck0 $t.conf $t.homelab $t.reachable
        assert equal $got $t.wants $"pacman.conf ($t.name): got ($got | to nuon)"
    }

    assert (dies {|| pacman-conf-lsck0 $PACMAN_LSCK0 true {|| false } }) "pacman.conf: a homelab machine with the lab down must die"
    let parallel = open --raw ($REPO | path join configs base pacman config pacman.conf) | lines | where $it =~ '^ParallelDownloads' | first

    let widths = [
        [name conf];
        ["set" "[options]\nParallelDownloads = 5\n"]
        ["commented" "[options]\n#ParallelDownloads = 5\n"]
        ["absent" "[options]\n"]
    ]

    for t in $widths {
        let got = pacman-conf-parallel $t.conf $REPO
        assert equal $got $"[options]\n($parallel)\n" $"pacman.conf parallel ($t.name): got ($got | to nuon)"
    }
}

# The timezone answer names a zone file: a region dir or a zoneinfo data file passes the pattern, never this.
def timezone-cases [repo: path]: nothing -> nothing {
    let root = $repo | path join zoneinfo
    mkdir ($root | path join Europe)
    "TZif2 zone data\n" | save ($root | path join Europe Berlin)
    "Leap 2016 Dec 31 23:59:60 + S\n" | save ($root | path join leapseconds)
    assert (timezone-known Europe/Berlin $root) "timezone: a zone file must pass"
    for z in [Europe leapseconds Europe/Nowhere] { assert not (timezone-known $z $root) $"timezone: ($z) must not pass" }
}

def zram-cases []: nothing -> nothing {
    let cases = [
        [name c wants];
        ["defaults" {repo: $REPO, options: {}} "zram-size = ram\ncompression-algorithm = zstd\n"]
        ["machine option" {repo: $REPO, options: {"base/zram": {size: "ram / 2"}}}
            "zram-size = ram / 2\ncompression-algorithm = zstd\n"]
    ]

    for c in $cases {
        let got = zram-config-render $c.c
        assert ($got | str contains $c.wants) $"zram ($c.name): ($got)"
        assert not ($got | str contains "@") $"zram ($c.name): a placeholder left: ($got)"
    }
}

# One RFC 1123 label: 63 characters pass, 64 and a dash at either end do not, nor another platform's name.
def hostname-cases []: nothing -> nothing {
    let q = open $QUESTIONS
    let e = $q.questions | where $it.id? == hostname | first
    let c = {platform: custom, platforms: [luca-pc server vm]}
    let label_63 = "a123456789-b123456789-c123456789-d123456789-e123456789-f1234567"

    let cases = [
        [name value wants];
        ["63 characters" $label_63 true]
        ["64 characters" $"($label_63)8" false]
        ["one character" "a" true]
        ["leading dash" "-host" false]
        ["trailing dash" "host-" false]
        ["a dot" "host.lan" false]
        ["another platform" "luca-pc" false]
        ["server on custom" "server" false]
    ]

    for t in $cases {
        assert equal (answer-valid $e $t.value $c) $t.wants $"hostname ($t.name)"
    }

    let refused = answer-invalid-text $q.messages $e $"($label_63)8" $c
    assert ($refused | str contains "63") $"hostname: the refusal names no length: ($refused)"
    assert ($refused | str contains "luca-pc") $"hostname: the refusal names no platforms: ($refused)"
}

# Without Setup Mode the secure boot question defaults to off; a current answer (the review or back walk) wins.
def secure-boot-cases []: nothing -> nothing {
    let q = open $QUESTIONS
    let e = $q.questions | where $it.id? == secure_boot | first

    assert equal (question-default $e {setup_mode: true}) microsoft "secure boot: setup mode"
    assert equal (question-default $e {setup_mode: false}) off "secure boot: no setup mode"
    let current = questions-with-current $q {secure_boot: microsoft} | get questions | where $it.id? == secure_boot | first
    assert equal (question-default $current {setup_mode: false}) microsoft "secure boot: the current answer wins"

    for setup_mode in [true false] {
        let shown = $e.options | where {|o| $o.when? == null or $o.when.setup_mode == $setup_mode } | get value
        assert equal ($shown | sort) [microsoft off own] $"secure boot: the options with setup_mode ($setup_mode)"
    }
}

def memory-cases []: nothing -> nothing {
    let m = (open $QUESTIONS).messages
    let meminfo = "MemTotal:        2014520 kB\nMemFree:          800000 kB\nMemAvailable:    1200000 kB\n"

    assert equal (meminfo-kib $meminfo MemTotal) 2014520 "meminfo: MemTotal"
    assert equal (meminfo-kib $meminfo MemAvailable) 1200000 "meminfo: MemAvailable"
    assert equal (meminfo-kib $meminfo SwapTotal) 0 "meminfo: an absent field"
    assert equal (luks-pbkdf-memory-kib 1200000) 300000 "luks: a quarter of MemAvailable on a small machine"
    assert equal (luks-pbkdf-memory-kib 16000000) 1048576 "luks: cryptsetup's default on a large one"
    assert equal (ram-short $m 2014520) null "ram: a 2 GiB machine passes"
    let short = ram-short $m 1000000
    assert ($short != null and ($short | str contains "2048")) $"ram: 1 GB must name the minimum: ($short)"
}

# Replies are "<exit code> <stdout>" lines; the log splits arguments by unit separators, calls by record separators.
def dialog-fake [dir: path, replies: list<string>]: nothing -> nothing {
    mkdir ($dir | path join bin)
    $replies | to text | save ($dir | path join replies)

    let script = [
        "#!/bin/sh"
        $"d=($dir)"
        'n=$(($(cat "$d/count" 2>/dev/null || echo 0) + 1)); echo "$n" > "$d/count"'
        'printf "%s\037" "$@" >> "$d/calls"; printf "\036" >> "$d/calls"'
        'line=$(sed -n "${n}p" "$d/replies")'
        'printf %s "${line#* }"'
        'exit "${line%% *}"'
    ]

    $script | to text | save ($dir | path join bin dialog)
    "#!/bin/sh\n" | save ($dir | path join bin clear)
    ^chmod +x ($dir | path join bin dialog) ($dir | path join bin clear)
}

def walk-cases [repo: path]: nothing -> nothing {
    let dir = $repo | path join walk
    let text = {kind: text, title: "{id}", text: "?", default: "", pattern: '^[a-z]{1,3}$', invalid: "'{value}': 1 to 3 letters"}

    let q = {
        questions: [
            ($text | merge {id: first, env: BOOTSTRAP_TEST_FIRST})
            ($text | merge {id: second, default: w, env: BOOTSTRAP_TEST_SECOND})
        ]
        messages: (open $QUESTIONS).messages
    }

    # first: abcd refused then x; second: Esc, back; first again (prefilled x): y; second: z
    dialog-fake $dir ["0 abcd" "0 x" "255 " "0 back" "0 y" "0 z"]
    let env_test = {PATH: ([($dir | path join bin)] ++ $env.PATH), BOOTSTRAP_TUI: "1", BOOTSTRAP_ASSUME_YES: "", TERM: xterm}
    let got = with-env $env_test { questions-walk $q {first: "", second: ""} }

    assert equal ($got | select first second) {first: y, second: z} $"walk: got ($got | to nuon)"
    let calls = open --raw ($dir | path join calls) | split row (char record_sep) | where $it != ""
        | each { split row (char unit_sep) | where $it != "" }
    assert equal ($calls | length) 6 $"walk: dialog calls ($calls | to nuon)"
    assert ($calls.1 | any { str contains "1 to 3 letters" }) $"walk: the refusal names no rule: ($calls.1)"
    assert equal ($calls.1 | last) abcd "walk: the refused answer is not kept"
    assert ($q.messages.stopped.back in $calls.3) $"walk: no back after an Esc: ($calls.3)"
    assert equal ($calls.4 | last) x "walk: back does not prefill the answer"
    assert equal ($calls.5 | last) w "walk: back drops the default of a question not answered yet"
}

# The checks bootstrap-run makes before its first effect, over the repo's own questions and constants, and what they refuse.
def check-cases []: nothing -> nothing {
    let q = open $QUESTIONS
    questions-check $q
    layout-check

    let broken = [
        [name questions];
        ["a default that is no option" ($q.questions | each {|e| if $e.id? == secure_boot { $e | merge {default: gone} } else { $e } })]
        ["a kind nothing asks" ($q.questions | each {|e| if $e.id? == locale { $e | merge {kind: slider} } else { $e } })]
        ["a when on a later answer" ($q.questions | each {|e| if $e.id? == keymap { $e | merge {when: {disk: "/dev/sda"}} } else { $e } })]
        ["the disk before its checks" ($q.questions | sort-by {|e| $e.step? == "install-checks" })]
    ]

    for t in $broken { assert (dies {|| questions-check ($q | merge {questions: $t.questions}) }) $"questions-check passed ($t.name)" }

    let c = {
        repo: $REPO, profile: custom, profile_file: "", capabilities: [], platform: custom, generic: true, server: false, homelab: false
        machine_wsl: false, host_wsl: false, form_factor: "", target_root: /mnt, disk: /dev/sda, encrypt: true, password: pass
        user_password: pass, root_password: "", username: ada, hostname: archlinux, keymap: us, locale: en_US.UTF-8, timezone: Europe/Berlin
        groups: [base core], secure_boot: microsoft, home_network: false, home_gateway: null, home_ssid: "", ssh_key: "", options: {}
    }

    answers-check $c
    for mode in $SECURE_BOOT_MODES { answers-check ($c | merge {secure_boot: $mode}) }
    answers-check ($c | merge {encrypt: false, password: ""})

    let refused = [
        {password: ""} {password: "pass\n"} {user_password: "a\nroot:b"} {disk: ""} {username: ""} {groups: [core]} {generic: false} {host_wsl: true}
        {capabilities: [secrets]} {home_gateway: "aa:bb:cc:dd:ee:ff"} {secure_boot: maybe} {homelab: true} {hostname: "a b"}
    ]

    for change in $refused { assert (dies {|| answers-check ($c | merge $change) }) $"answers-check passed ($change | to nuon)" }
}

# every repo file the install reads by a literal path: a module moved or merged must take its install path along
def repo-path-cases []: nothing -> nothing {
    let source = open --raw ($REPO | path join scripts lib bootstrap.nu)
    let joined = $source | parse --regex 'path join configs (?<parts>[\w./ -]+?)\)'
        | get parts | each { $"configs/($in | str replace --all ' ' '/')" }
    let quoted = $source | parse --regex '"(?<path>configs/[\w./-]+)"' | get path
    let missing = $joined ++ $quoted | where {|p| not ($REPO | path join $p | path exists) }
    assert ($joined | is-not-empty) "bootstrap.test: found no repo path the install reads"
    assert ($missing | is-empty) $"bootstrap.test: the install reads repo paths that do not exist: ($missing | str join ', ')"
}

def main [] {
    let repo = fixture

    try {
        profile-cases $repo; platform-cases $repo; groups-cases $repo; marker-cases $repo; pacman-conf-cases; timezone-cases $repo; zram-cases
        hostname-cases; secure-boot-cases; memory-cases; walk-cases $repo; check-cases; repo-path-cases
    } catch {|e| rm --recursive --force $repo; error make $e }

    rm --recursive --force $repo
}
