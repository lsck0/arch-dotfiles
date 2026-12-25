#!/usr/bin/env -S nu --no-config-file
# Each declaration helper's output by table: rendered text, argv per layer and flags, and what it leaves alone.
use module.nu [
    ac-power-rules dir-private env-path-append user-hook desktop-set decls-flatten polkit-rules udev-reload udev-rules
    unit-dir unit-restart unit-timer mcp-uvx mcp-compat mcp-servers xwayland-scale-for skill-dirs skills-link
    sync-link group-members group-members-remove
]
use std/assert
use checks.nu [stubs-save]

def hook-cases []: nothing -> nothing {
    let braked = user-hook t scripts/x.nu --watch ["%h/x"] | get 1.content
    assert ($braked | str contains "StartLimitBurst=") "a hook keeps its start limit"
    assert ($braked =~ 'ExecStartPre=/usr/bin/sleep 2\nExecStart=') $"a hook waits before it runs:\n($braked)"
    let bare = user-hook t scripts/x.nu --no-brake --watch ["%h/x"] | get 1.content
    assert not ($bare =~ 'StartLimitBurst=|ExecStartPre=') $"--no-brake has neither:\n($bare)"
}

def main [] {
    hook-cases
    let action = "\n[Desktop Action new]\nExec=app --new\nIcon=new\n"
    let entry = $"[Desktop Entry]\nName=App\nExec=app %U\nX-Key.a=1\nName[de]=Anw\n($action)"

    let cases = [
        [name values wants];
        ["plain value" {Exec: "app --flag %U"} ($entry | str replace "Exec=app %U" "Exec=app --flag %U")]
        ["dollar in the value" {Exec: "env A=$HOME app $1"} ($entry | str replace "Exec=app %U" "Exec=env A=$HOME app $1")]
        ["regex in the key" {"X-Key.a": 2} ($entry | str replace "X-Key.a=1" "X-Key.a=2")]
        ["localized key kept" {Name: "Tool"} ($entry | str replace "Name=App" "Name=Tool")]
        ["absent key, present in an action" {Icon: "app"} ($entry | str replace "]\nName=App" "]\nIcon=app\nName=App")]
        ["absent key with a dollar" {NoDisplay: true, X-Run: "a $1"} ($entry | str replace "]\nName" "]\nNoDisplay=true\nX-Run=a $1\nName")]
        ["present and absent" {NoDisplay: false, Name: "Tool"} ($entry | str replace "]\nName=App" "]\nNoDisplay=false\nName=Tool")]
        ["no values" {} $entry]
    ]

    for c in $cases {
        let got = $entry | desktop-set $c.values
        assert equal $got $c.wants $"($c.name): got ($got | to nuon), wants ($c.wants | to nuon)"
    }

    let a = {kind: file, dest: a, meta: {nested: {kept: true}}}
    let b = {kind: unit, name: b}

    let flat = [
        [name value wants];
        ["null" null []]
        ["single" $a [$a]]
        ["empty" [] []]
        ["three deep" [$a [[$b null] []] [[[$a]]]] [$a $b $a]]
    ]

    for c in $flat {
        let got = $c.value | decls-flatten
        assert equal $got $c.wants $"($c.name): got ($got | to nuon), wants ($c.wants | to nuon)"
    }

    let guarded = {|layer verb| [sh -c $"! systemctl --($layer) cat x.service >/dev/null 2>&1 || systemctl --($layer) ($verb) x.service"] }

    let restarts = [
        [name layer got wants];
        ["user restart" user {|| unit-restart x.service } (do $guarded user restart)]
        ["system restart" system {|| unit-restart x.service } (do $guarded system restart)]
        ["reload" system {|| unit-restart x.service --reload } (do $guarded system reload-or-restart)]
        ["if running" user {|| unit-restart x.service --if-running } (do $guarded user try-restart)]
        ["reload if running" system {|| unit-restart x.service --reload --if-running } (do $guarded system try-reload-or-restart)]
    ]

    for c in $restarts {
        let got = with-env {DOT_LAYER: $c.layer} { do $c.got }
        assert equal $got $c.wants $"($c.name): got ($got | to nuon), wants ($c.wants | to nuon)"
    }

    let reload = [udevadm control --reload]
    let none = if false { "" }

    let reloads = [
        [name got wants];
        ["bare" (udev-reload) $reload]
        ["trigger" (udev-reload --action=add --subsystem-match=net)
            [sh -c "udevadm control --reload && udevadm trigger --action=add --subsystem-match=net"]]
        ["trigger and" (udev-reload --subsystem-match=input --and "systemctl restart x.service")
            [sh -c "udevadm control --reload && udevadm trigger --subsystem-match=input && systemctl restart x.service"]]
        ["null and" (udev-reload --subsystem-match=input --and $none) [sh -c "udevadm control --reload && udevadm trigger --subsystem-match=input"]]
        ["and alone" (udev-reload --and "true") [sh -c "udevadm control --reload && true"]]
    ]

    for c in $reloads {
        assert equal $c.got $c.wants $"($c.name): got ($c.got | to nuon), wants ($c.wants | to nuon)"
    }

    let install = "\n[Install]\nWantedBy=timers.target\n"
    let ac = "# mains only: 99-x-ac.rules stops it on battery and starts it at the plug-in, where Persistent= catches up\n"

    let timers = [
        [name decls wants];
        ["calendar" (unit-timer x.timer "X weekly" --calendar weekly --delay 1h)
            $"[Unit]\nDescription=X weekly\n\n[Timer]\nOnCalendar=weekly\nPersistent=true\nRandomizedDelaySec=1h\n($install)"]
        ["monotonic" (unit-timer x.timer "X" --boot 2min --startup 1min --every 5min --accuracy 1min)
            $"[Unit]\nDescription=X\n\n[Timer]\nOnBootSec=2min\nOnStartupSec=1min\nOnUnitActiveSec=5min\nAccuracySec=1min\n($install)"]
    ]

    for c in $timers {
        let got = $c.decls | get 0
        assert equal $got.content $c.wants $"unit-timer ($c.name): got ($got.content | to nuon), wants ($c.wants | to nuon)"
        assert equal $got.target (unit-dir | path join x.timer) $"unit-timer ($c.name): target ($got.target)"
    }

    let mains = with-env {DOT_LAYER: system} { unit-timer x.timer "X" --calendar monthly --ac-power --enable --now }
    let mains_timer = $"[Unit]\nDescription=X\n($ac)ConditionACPower=true\n\n[Timer]\nOnCalendar=monthly\nPersistent=true\n($install)"

    assert equal $mains.0.content $mains_timer $"unit-timer on mains: got ($mains.0.content | to nuon)"

    let mains_rule = [
        '# x.timer on mains only (ConditionACPower): stopped on battery, started again at the plug-in'
        'SUBSYSTEM=="power_supply", ATTR{type}=="Mains", ATTR{online}=="0", RUN+="/usr/bin/systemctl --no-block stop x.timer"'
        'SUBSYSTEM=="power_supply", ATTR{type}=="Mains", ATTR{online}=="1", RUN+="/usr/bin/systemctl --no-block start x.timer"'
        ''
    ] | str join "\n"

    let wants = [[kind target]; [file /etc/systemd/system/x.timer] [file /etc/udev/rules.d/99-x-ac.rules] [unit x.timer]]
    assert equal ($mains | select kind target) $wants $"unit-timer --ac-power: ($mains | to nuon)"
    assert equal ($mains.1 | select content then) {content: $mains_rule, then: $reload} $"unit-timer --ac-power rule: ($mains.1 | to nuon)"
    let units = with-env {DOT_LAYER: system} { ac-power-rules y a.service b.timer }
    assert equal $units.target /etc/udev/rules.d/99-y-ac.rules $"ac-power-rules target: ($units.target)"
    assert ($units.content | str contains 'RUN+="/usr/bin/systemctl --no-block stop a.service b.timer"') $"ac-power-rules units:\n($units.content)"
    let user = try { with-env {DOT_LAYER: user} { unit-timer x.timer "X" --calendar monthly --ac-power }; false } catch { true }
    assert $user "unit-timer --ac-power refuses the user layer: udev rules are root's"
    let enabled = with-env {DOT_LAYER: system} { unit-timer x.timer "X" --calendar daily --enable --now }
    assert equal ($enabled | select kind target) [[kind target]; [file /etc/systemd/system/x.timer] [unit x.timer]] (
        $"unit-timer enabled: ($enabled | to nuon)"
    )
    assert equal ($enabled.1 | select state now) {state: enabled, now: true} $"unit-timer enabled: ($enabled.1 | to nuon)"
    let dir = mktemp --directory
    cd $dir
    "a @K@ b" | save x.rules
    let src = $dir | path join x.rules
    let udev = "/etc/udev/rules.d/x.rules"
    let polkit = "/etc/polkit-1/rules.d"

    let rules = [
        [name decl wants];
        ["udev reload" (udev-rules x.rules) {target: $udev, source: $src, then: $reload}]
        ["udev trigger" (udev-rules x.rules --subsystem-match=block) {target: $udev, source: $src, then: (udev-reload --subsystem-match=block)}]
        ["udev own then" (udev-rules x.rules --then [a b]) {target: $udev, source: $src, then: [a b]}]
        ["polkit copy" (polkit-rules x.rules) {target: $"($polkit)/x.rules", source: $src, content: null}]
        ["polkit renamed" (polkit-rules x.rules --name 50-y.rules) {target: $"($polkit)/50-y.rules", source: $src}]
        ["polkit rendered" (polkit-rules x.rules --values {K: 1}) {target: $"($polkit)/x.rules", source: null, content: "a 1 b"}]
    ]

    for c in $rules {
        let got = $c.decl | select ...($c.wants | columns)
        assert equal $got $c.wants $"($c.name): got ($got | to nuon), wants ($c.wants | to nuon)"
    }

    if (which uv | is-not-empty) {
        let venv = $dir | path join data mcp tool
        let decls = with-env {XDG_DATA_HOME: ($dir | path join data), PATH: (agents-path $dir [claude])} {
            mcp-uvx tool "tool-mcp==1.2" "2026-01-01" [tool-mcp serve] tool_mcp --python "3.12" --env-vars {A: b}
        }

        let build = $decls | first

        let wants = {
            kind: exec, creates: ($venv | path join bin python), key: "tool-mcp==1.2@2026-01-01-py3.12", network: true, undo: [rm -rf $venv]
        }

        assert equal ($build | select kind creates key network undo) $wants $"mcp-uvx build: ($build | to nuon)"
        assert equal ($build.argv | skip 3) [$venv "2026-01-01" "" "3.12" tool_mcp "" tool-mcp "tool-mcp==1.2"] (
            $"mcp-uvx build argv: ($build.argv | to nuon)"
        )
        # a build that fails leaves the live venv, and so the registered command, as it was
        mkdir ($venv | path join bin)
        "live\n" | save ($venv | path join bin tool-mcp)
        let absent = $build.argv | skip 1 | each { if $in == "tool-mcp==1.2" { "mcp-uvx-test-absent==0" } else { $in } }
        let failed = with-env {UV_OFFLINE: 1, UV_CACHE_DIR: ($dir | path join uv-cache)} { ^$build.argv.0 ...$absent | complete }
        assert ($failed.exit_code != 0) "mcp-uvx build: installing a package no index has went through"
        assert equal (open --raw ($venv | path join bin tool-mcp)) "live\n" "mcp-uvx build: a failed build replaced the live venv"
        # the done check follows bin/python, so a venv whose interpreter is gone counts as not built
        ^ln -s ($dir | path join gone-python) ($venv | path join bin python)
        assert not ($build.creates | path exists) "mcp-uvx build: a venv with a dead python counts as built"
        let claude = $decls | skip 1 | first | get edits.0.value
        assert equal $claude {type: stdio, command: ($venv | path join bin tool-mcp), args: [serve], env: {A: b}} (
            $"mcp-uvx registration: ($claude | to nuon)"
        )
    }

    if (which uv | is-not-empty) { mcp-compat-cases $dir }
    mcp-servers-cases $dir
    cd ($dir | path dirname)
    rm --recursive $dir
    xwayland-cases
    skills-cases
    sync-link-cases
    dir-cases
    group-members-remove-cases
}

# Against the live /etc/group: a group nobody is in, and the first one with members, if any.
def group-members-remove-cases [] {
    assert equal (group-members-remove dot-test-absent-group) [] "group-members-remove: decls for a group without members"
    let group = open /etc/group | lines | parse "{name}:{x}:{gid}:{members}" | where members != "" | get --optional 0.name
    if $group == null { return }
    let got = group-members-remove $group | select kind target argv
    let wants = group-members $group | each {|m| {kind: exec, target: $"($group) drops ($m)", argv: [gpasswd -d $m $group]} }

    assert equal $got $wants $"group-members-remove ($group): got ($got | to nuon)"
}

# A PATH of uv and stub commands for agents alone, so which agents count as installed is the test's choice.
def agents-path [dir: path, agents: list<string>]: nothing -> list<string> {
    let bin = $dir | path join $"agents-(agents-key $agents)"
    stubs-save $bin ($agents | each {|agent| {$agent: ""} } | into record) --shebang "#!/bin/sh"

    let uv = which uv | get --optional 0.path
    if $uv != null { ^ln -sf $uv ($bin | path join uv) }
    [$bin]
}

def agents-key [agents: list<string>]: nothing -> string { if ($agents | is-empty) { "none" } else { $agents | str join "-" } }

def mcp-servers-cases [dir: path] {
    let spec = {type: stdio, command: /bin/true, args: []}

    let cases = [
        [agents wants];
        [[] []]
        [[gemini] [".gemini/settings.json"]]
        [[claude copilot] [".claude.json" ".copilot/mcp-config.json"]]
    ]

    for c in $cases {
        let files = with-env {PATH: (agents-path $dir $c.agents)} { mcp-servers {tool: $spec} } | get target | each { path relative-to $nu.home-dir }
        assert equal $files $c.wants $"mcp-servers with ($c.agents | to nuon) installed: ($files | to nuon)"
    }
}

def mcp-compat-cases [dir: path] {
    let built = with-env {XDG_DATA_HOME: ($dir | path join data)} { mcp-compat tool [mcp-compat-test-absent==0] }
    let venv = $built.python | path dirname | path dirname
    let argv = $built.decl.argv

    mkdir ($venv | path join bin)
    "live\n" | save ($venv | path join bin tool)
    let failed = with-env {UV_OFFLINE: 1, UV_CACHE_DIR: ($dir | path join uv-cache)} { ^$argv.0 ...($argv | skip 1) | complete }
    assert ($failed.exit_code != 0 and ($failed.stderr | str contains mcp-compat-test-absent)) (
        $"mcp-compat build: not refused for the absent package: ($failed.stderr)"
    )
    assert equal (open --raw ($venv | path join bin tool)) "live\n" "mcp-compat build: a failed build replaced the live venv"
}

def skills-cases [] {
    let dir = mktemp --directory
    mkdir ($dir | path join l-b) ($dir | path join l-a) ($dir | path join other)
    touch ($dir | path join l-file)
    ^ln -s ($dir | path join l-a) ($dir | path join l-link)
    let dirs = skill-dirs $dir
    assert equal $dirs [($dir | path join l-a) ($dir | path join l-b)] $"skill-dirs: ($dirs | to nuon)"
    let links = skills-link $dir
    assert ($links | all {|d| $d.kind == link and $d.source in $dirs and ($d.target | path basename) == ($d.source | path basename) }) (
        $"skills-link: ($links | to nuon)"
    )
    assert equal (($links | length) mod 2) 0 $"skills-link: not both dirs per harness: ($links | to nuon)"
    rm --recursive $dir
}

const LIB = path self .

# sync-link in a nu of its own, for the note it prints.
def sync-link-run [live: path, synced: path, same: bool]: nothing -> record {
    let call = $"use module.nu [sync-link]; sync-link ($live | to nuon) ($synced | to nuon) test --same=($same)"
    ^$nu.current-exe --no-config-file -I $LIB -c $call | complete
}

def sync-link-cases [] {
    let cases = [
        [name live synced same linked];
        ["absent" null [a] false true]
        ["empty" [] [a] false true]
        ["holding data" [a] [a] false false]
        ["identical with --same" [a] [a] true true]
        ["different with --same" [b] [a] true false]
        ["no synced copy" [] null false false]
    ]

    for c in $cases {
        let dir = mktemp --directory
        let live = $dir | path join nested live
        let synced = $dir | path join synced

        if $c.synced != null { mkdir $synced; $c.synced | each {|f| $f | save ($synced | path join $f) } }
        if $c.live != null { mkdir $live; $c.live | each {|f| $f | save ($live | path join $f) } }
        let note = sync-link-run $live $synced $c.same
        assert equal $note.exit_code 0 $"sync-link ($c.name): ($note | to nuon)"
        let linked = ($live | path type) == symlink and (($live | path expand) == $synced)
        assert equal $linked $c.linked $"sync-link ($c.name): linked ($linked)"

        if not $c.linked and $c.live != null and ($c.live | is-not-empty) {
            assert ($note.stdout =~ "note: test: ") $"sync-link ($c.name): no note: ($note | to nuon)"
            assert equal (ls $live | get name | path basename) $c.live $"sync-link ($c.name): the live data changed"
        }

        if $c.linked { assert equal (sync-link-run $live $synced false).stdout "" $"sync-link ($c.name): a second run did something" }
        rm --recursive $dir
    }
}

def xwayland-cases [] {
    let k4 = {output: DP-1, mode: "3840x2160@144", position: "0x0", scale: 1.0}
    let fhd = {output: DP-2, mode: "1920x1080@60", position: "3840x0", scale: 1.666667}
    let panel = {output: eDP-1, mode: "2880x1800", position: auto, scale: 2.0}
    let hypr = {|o| {deps: {"desktop/hyprland": ({xwayland_scale: null, monitors: null, main_monitor: null} | merge $o)}} }

    let cases = [
        [name cfg form wants];
        ["no compositor read" {deps: {}} desktop 2]
        ["no compositor read, laptop" {} laptop 1]
        ["option set" (do $hypr {xwayland_scale: 3, monitors: [$k4]}) desktop 3]
        ["set monitors beat the form factor" (do $hypr {monitors: [$k4 $fhd]}) desktop 1]
        ["main monitor named" (do $hypr {monitors: [$k4 $fhd], main_monitor: DP-2}) desktop 2]
        ["internal panel is main" (do $hypr {monitors: [$k4 $panel]}) laptop 2]
        ["no monitors" (do $hypr {}) laptop 1]
        ["auto scale" (do $hypr {monitors: [($k4 | update scale auto)]}) desktop 2]
    ]

    for c in $cases {
        let got = with-env {FORM_FACTOR: $c.form} { xwayland-scale-for $c.cfg }
        assert equal $got $c.wants $"xwayland-scale-for ($c.name): got ($got), wants ($c.wants)"
    }
}

def dir-cases [] {
    let path = with-env {XDG_CONFIG_HOME: /c} { env-path-append tool /a/bin /b/bin }
    assert equal $path.target /c/environment.d/tool.conf "env-path-append: the drop-in's path"
    assert equal $path.content "PATH=${PATH}:/a/bin:/b/bin\n" "env-path-append: the dirs after the session's PATH"

    let dir = mktemp --directory
    let open = $dir | path join open
    mkdir $open
    ^chmod 755 $open
    let decl = dir-private $open
    assert equal $decl.argv [install -d -m "700" $open] "dir-private: install narrows an existing dir too"
    assert not $decl.done "dir-private: a 0755 dir is due"
    ^chmod 700 $open
    assert (dir-private $open).done "dir-private: a 0700 dir is done"
    assert not (dir-private ($dir | path join absent)).done "dir-private: a missing dir is due"
    rm --recursive $dir
}
