#!/usr/bin/env -S nu --no-config-file
# Every failure names its cause and hint, also through a crash, a tty's rendering and a reinstall's two failures.
use cause.nu [
    command-package FILES_DB_MISSING LINKED_OFF_PATH cause-from-error cause-from-output cause-text cause-hint
    failure-line failure-parse failures-group failure-is-system PACKAGES_FIX ONLINE_ESCAPE
]
use converge.nu [apply-module]
use pipeline.nu [module-failure]
use system-apply.nu [pacman-failure]
use doctor.nu [failures-reports]
use std/assert

const ABSENT = "dot-cause-test-absent"

def wants [what: string, got: string, parts: list<string>]: nothing -> nothing {
    assert ($parts | is-not-empty) $"($what): wants nothing, any answer passes"
    assert ("" not-in $parts) $"($what): the empty text is in every answer"
    for p in $parts { assert ($got | str contains $p) $"($what): ($got | to nuon) lacks ($p | to nuon)" }
}

def action [kind: string, target: string, argv: list<string>]: nothing -> record {
    assert ($kind != exec or ($argv | is-not-empty)) $"action ($target): an exec without a command"
    let decl = {kind: $kind, target: $target, argv: $argv, then: [], creates: null}
    {module: test/cause, kind: $kind, target: $target, reason: "", before: null, after: null, decl: $decl}
}

def exec-cases [dir: path]: nothing -> nothing {
    let failing = apply-module [(action exec "fails" [sh -c "echo first >&2; echo the real reason >&2; exit 3"])] $dir user | first
    assert not $failing.ok "a command exiting 3 counted as ok"
    wants "failing exec" $failing.error ["`sh -c 'echo first >&2; echo the real reason >&2; exit 3'`" "exited 3" "the real reason"]
    let absent = apply-module [(action exec "absent" [$ABSENT --flag])] $dir user | first
    wants "absent exec" $absent.error [$"($ABSENT) not installed" "no package known"]
    # setsid's line per LC_MESSAGES: a missing argv[0] is named in any language, and only on setsid's own exit code
    let german = "konnte nicht ausgef\u{fc}hrt werden"

    let execs = [
        [what command exit_code output wants];
        ["absent, package known" "lsusb -d 1050:" 127 "setsid: failed to execute lsusb: No such file or directory" "lsusb not installed (usbutils)"]
        ["absent, German" "lsusb -d 1050:" 127 $"setsid: lsusb ($german): Datei oder Verzeichnis nicht gefunden" "lsusb not installed (usbutils)"]
        ["absent, German, no package" $"($ABSENT) --flag" 127 $"setsid: ($ABSENT) ($german): Datei oder Verzeichnis nicht gefunden"
            $"($ABSENT) not installed \(no package known\)"]
        ["not executable, German" "lsusb -d 1050:" 126 $"setsid: lsusb ($german): Keine Berechtigung" "`lsusb -d 1050:` exited 126"]
        ["127 of the command itself" "sh -c lsusb" 127 "sh: line 1: lsusb: command not found" "`sh -c lsusb` exited 127"]
        ["a step's nu, not the step" "step lsusb" 127 $"setsid: nu ($german): Datei oder Verzeichnis nicht gefunden" "`step lsusb` exited 127"]
        ["a JVM's exception, not its frames" "coursier bootstrap" 1
            ("Exception in thread \"main\" java.io.IOException: no route\n\tat a.B.c(B.java:1)\nCaused by: java.net.ConnectException: refused\n"
                + "\tat d.E.f(Unknown Source)\n\t... 3 more")
            "exited 1: Exception in thread \"main\" java.io.IOException: no route / Caused by: java.net.ConnectException: refused"]
    ]

    for e in $execs { wants $e.what (cause-text (cause-from-output $e.command $e.exit_code $e.output)) [$e.wants] }

    # the real setsid under a German locale, where the machine has one
    if (^locale -a | lines | any { $in =~ '^de_DE\.(?i:utf-?8)$' }) {
        let real = with-env {LC_ALL: "de_DE.UTF-8", LANGUAGE: "de"} { ^setsid --wait $ABSENT --flag | complete }
        wants "absent, setsid's own German" (cause-text (cause-from-output $"($ABSENT) --flag" $real.exit_code $real.stderr)) [
            $"($ABSENT) not installed"
        ]
    }

    assert equal (with-env {DOT_PACMAN_SYNC_DIR: $dir} { command-package lsusb }) $FILES_DB_MISSING "a sync dir without a files db answered a package"
}

def step-cases [dir: path]: nothing -> nothing {
    [
        "export def probe-exit [] { ^sh -c 'echo again >&2; exit 5'; print unreachable }"
        $"export def probe-absent [] { ^($ABSENT) -d 1050: | complete }"
        "export def probe-made [] { error make {msg: 'the module says why'} }"
        "export def probe-tail [] { ^sh -c 'echo last words >&2; exit 6' }"
    ] | str join "\n" | save --force ($dir | path join mod.nu)

    let exited = apply-module [(action step probe-exit [])] $dir user | first
    wants "step exiting" $exited.error ["`sh -c 'echo again >&2; exit 5'`" "exited 5" "again" "mod.nu:1"]
    let tail = apply-module [(action step probe-tail [])] $dir user | first
    # nushell 0.117 raises on a failing last external too, so the cause names it like a mid-step one
    wants "step ending on a failing command" $tail.error ["`sh -c 'echo last words >&2; exit 6'`" "exited 6" "last words" "mod.nu:4"]
    let absent = apply-module [(action step probe-absent [])] $dir user | first
    wants "step absent" $absent.error [$"($ABSENT) not installed" "mod.nu:2"]
    let made = apply-module [(action step probe-made [])] $dir user | first
    assert equal $made.error "the module says why" $"step error make: ($made.error | to nuon)"
}

# a VM run's nvim prefetch: no newline after its progress, so the error began mid-line and wrapped at 80 columns
def wrapped-cases []: nothing -> nothing {
    let output = [
        "Downloading websocat 99.1%"
        "All binaries downloaded to /home/u/typst-preview/Error: nu::shell::error"
        ""
        "  x 1 tools are not installed after the restore (:MasonLog, :checkhealth nvim-"
        "  | treesitter): mason/gopls"
        "     ,-[/repo/configs/programming/nvim/mod.nu:121:20]"
        " 120 |     if ($missing | is-not-empty) {"
        " 121 |         error make {msg: $\"($missing | length) tools\"}"
        "     :                    ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^"
        " 122 |     }"
        "     `----"
    ] | str join "\n"

    let text = cause-text (cause-from-output "step prefetch" 1 $output)
    wants "error mid-line" $text [
        "1 tools are not installed after the restore (:MasonLog, :checkhealth nvim- treesitter): mason/gopls"
        "All binaries downloaded to /home/u/typst-preview/"
    ]
    for junk in ["^^^" "122 |" "`----"] {
        assert not ($text | str contains $junk) $"error mid-line: ($text | to nuon) carries the snippet's ($junk | to nuon)"
    }
}

def caught-cases [dir: path]: nothing -> nothing {
    let file = $dir | path join caught.nu
    ($"export def unlock [] {\n    if true { ^($ABSENT) -d 1050: | complete }\n}\n"
        + "export def code [] {\n    ^sh -c 'exit 7'\n    print unreachable\n}\n") | save --force $file
    let src = $"use ($file | to nuon) [unlock code]; use cause.nu [cause-from-error cause-text]\n"
    let run = {|call|
        let code = $"($src)try { ($call) } catch {|e| print $\"cause: \(cause-text \(cause-from-error $e\)\)\" }"
        ^$nu.current-exe --no-config-file -I ($env.FILE_PWD) -c $code | str trim
    }

    assert equal (do $run "null") "" "caught: a call that succeeds names a cause"
    wants "caught absent" (do $run unlock) [$"($ABSENT) not installed" "caught.nu:2"]
    wants "caught exit" (do $run code) ["`sh -c 'exit 7'`" "exited 7" "caught.nu:5"]
}

# A teed apply forces colour, so its errors render as for a tty, box drawing too, and still name their cause.
def tty-cases [dir: path]: nothing -> nothing {
    let file = $dir | path join tty.nu
    $"export def code [] {\n    ^sh -c 'exit 7'\n    print unreachable\n}\nexport def absent [] {\n    ^($ABSENT) -d 1050:\n}\n" | save --force $file
    let probe = $dir | path join tty-probe.nu

    [
        $"use ($file | to nuon) [code absent]"
        "use cause.nu [cause-from-error cause-text]"
        ("def shown [e: record] { print $\"fancy=($e.rendered | str contains \(ansi reset\)) and "
            + "($e.rendered | str contains \(char --unicode '2502'\))\"; print $\"cause: \(cause-text \(cause-from-error $e\)\)\" }")
        "try { code } catch {|e| shown $e }"
        "try { absent } catch {|e| shown $e }"
    ] | str join "\n" | save --force $probe

    let run = ^script -qe -c $"($nu.current-exe) --no-config-file -I ($env.FILE_PWD) ($probe)" /dev/null | complete
    # a terminal title nushell sets can lead a line: the probe's lines are found by their markers
    let out = $run.stdout | ansi strip | lines

    assert equal ($out | where $it =~ 'fancy=true and true$' | length) 2 (
        $"the probe did not render for a tty, exit ($run.exit_code): ($out | to nuon)"
    )
    let causes = $out | parse --regex 'cause: (?<text>.*?)\s*$' | get text
    wants "tty exit" ($causes | get --optional 0 | default "") ["`sh -c 'exit 7'`" "exited 7" "tty.nu:2"]
    wants "tty absent" ($causes | get --optional 1 | default "") [$"($ABSENT) not installed" "tty.nu:6"]
}

def hint-cases []: nothing -> nothing {
    # a command a module linked into ~/.local/bin, run where PATH lacks the dir (a system unit): no package to install
    let linked = {message: "", command: "fence true", name: fence, exit_code: 127, missing: true, package: $LINKED_OFF_PATH, stderr: [], at: null}
    wants "linked, off PATH" (cause-text $linked) ["fence not on PATH" "~/.local/bin"]
    # nushell's own wording for a file it may not read
    let denied: string = try { open --raw /etc/shadow | ignore; "" } catch {|e| cause-text (cause-from-error $e) }
    assert ($denied != "") "hints: /etc/shadow was readable, so its case would test no refusal"

    let cases = [
        [text class fix];
        ["lsusb not installed (usbutils) (at configs/base/yubikey/yubikey.nu:242)" missing $PACKAGES_FIX]
        [
            ("doom sync: fatal: unable to access 'https://codeberg.org/x.git/': Failed to connect to codeberg.org:443 after 1236 ms: Could not "
                + "connect to server") unreachable "codeberg.org did not answer"]
        [$"fence not on PATH \(($LINKED_OFF_PATH)\)" off-path "login shell"]
        ["error: failed retrieving file 'core.db' from mirror.lsck0.dev : Could not resolve host: mirror.lsck0.dev" dns $ONLINE_ESCAPE]
        ["error: failed retrieving file 'x' : The requested URL returned error: 429" refused "429, a rate ban"]
        ["`pacman -S foo` exited 1: error: target not found: foo" not-found "no repo has foo"]
        ["warning: cannot resolve \"libbar\", a dependency of \"foo\" / error: unable to satisfy dependency 'libbar>=2' required by foo" unsatisfied
            "no repo has libbar>=2"]
        ["configs/secrets/keys/x.age starts with \\0GITCRYPT" locked "dot secrets unlock"]
        ["secrets are locked" locked "dot secrets unlock"]
        ["audit: apparmor=\"DENIED\" operation=\"open\" profile=\"foo\"" apparmor "l-dotfiles-apparmor-profile"]
        [
            ("`systemctl --user restart a.service` exited 1: Job for a.service failed because the control process exited with error code. / See "
                + "\"systemctl --user status a.service\" for details.") unit "journalctl --user -u a.service -b"]
        ["`systemctl restart b.service` exited 1: Job for b.service failed because a timeout was exceeded." unit "journalctl -u b.service -b"]
        [$"`curl -o system.img x` timed out after (90min); fix: x" timeout "hung past its bound (1hr 30min)"]
        [$"`sleep 9` timed out after (2min)" timeout "hung past its bound (2min)"]
        ["`sudo true` exited 1: sudo: a terminal is required to read the password" root "dot apply --system"]
        ["`sudo true` exited 1: sudo: 3 incorrect password attempts" root "dot apply --system"]
        ["`install -m 600 x /etc/y` exited 1: install: cannot create regular file '/etc/y': Permission denied" root "dot apply --system"]
        ["`tee /run/x` exited 1: tee: /run/x: Permission denied" root "dot apply --system"]
        ["`tee /sys/class/x` exited 1: tee: /sys/class/x: Permission denied" root "dot apply --system"]
        [$denied root "dot apply --system"]
        ["`git fetch origin` exited 128: git@github.com: Permission denied (publickey). / fatal: Could not read from remote repository." null null]
        ["`cp a ~/x` exited 1: cp: cannot create regular file '/home/u/x': Permission denied" null null]
        ["`tee /run/user/1000/x` exited 1: tee: /run/user/1000/x: Permission denied" null null]
        ["`cat /dev/ttyUSB0` exited 1: cat: /dev/ttyUSB0: Permission denied" null null]
        ["plain failure nobody classified" null null]
        ["`aa-status` exited 4 (at configs/base/apparmor/mod.nu:12)" null null]
    ]

    for c in $cases {
        let h = cause-hint $c.text
        assert equal ($h.class? | default null) $c.class $"hint of ($c.text | to nuon): class ($h.class? | to nuon), wants ($c.class | to nuon)"
        if $c.fix != null { wants $"fix of ($c.class)" $h.fix [$c.fix] }
    }
}

def group-cases []: nothing -> nothing {
    let lines = [
        "dot secrets unlock: secrets are locked; fix: dot secrets unlock (YubiKey)"
        "system layer config: sudo exited 1, root recorded no failure; fix: dot apply --system at a terminal"
        "base/a link/exec x: a not installed (pkg-a); fix: dot apply --packages"
        "base/b link/step y: `systemctl restart b.service` exited 1: Job for b.service failed; fix: journalctl -u b.service -b"
        "base/c system/exec z: c not installed (pkg-c); fix: dot apply --packages"
        "base/d link/eval: Cannot find column 'q'"
        "base/e link/eval: Cannot find column 'q'"
        "base/a link/exec x: a not installed (pkg-a); fix: dot apply --packages"
        "base/f"
    ]

    let got = failures-group $lines

    let expected = [
        "dot secrets unlock: secrets are locked; fix: dot secrets unlock (YubiKey)"
        "2 modules (base/a base/c): not installed: a (pkg-a), c (pkg-c); fix: dot apply --packages"
        "base/b link/step y: `systemctl restart b.service` exited 1: Job for b.service failed; fix: journalctl -u b.service -b"
        "2 modules (base/d base/e): Cannot find column 'q'"
        "base/f"
        "system layer config: sudo exited 1, root recorded no failure; fix: dot apply --system at a terminal"
    ]

    assert equal $got $expected "grouping"

    let units = failures-group [
        "base/b link/step y: Job for b.service failed; fix: journalctl -u b.service -b"
        "base/g link/step y: Job for g.service failed; fix: journalctl -u g.service -b"
    ]

    assert equal $units ["2 modules (base/b base/g): units failing to start: b.service, g.service; fix: journalctl -u <unit> -b"] (
        $"unit group: ($units | to nuon)"
    )
    let p = failure-parse "base/a link/update ~/.config/a: `x` exited 1: a: b; fix: do this"
    assert equal $p {subject: base/a, where: "link/update ~/.config/a", text: "`x` exited 1: a: b", fix: "do this"} $"parse: ($p | to nuon)"

    let systems = [
        ["base/boot system/step commit: x" true] ["system layer pacman the install pass: y" true]
        ["base/x link/eval: z" false] ["dot secrets unlock: w" false]
    ]

    for s in $systems { assert equal (failure-is-system $s.0) $s.1 $"failure-is-system ($s.0)" }
}

# crash.json, PANIC and dot log --trace name one cause in strict JSON; the next run that goes through retires it.
def crash-cases [dir: path]: nothing -> nothing {
    let state = $dir | path join state
    let file = $dir | path join crashing.nu

    "export def crash [] {\n    ^sh -c 'echo the crash reason >&2; exit 4'\n    print unreachable\n}\n" | save --force $file
    let call = $"use ($file | to nuon) [crash]; use cli.nu [guarded]; guarded probe --read-only { crash }"
    # FORCE_COLOR: the rendered error as a terminal run gets it
    with-env {XDG_STATE_HOME: $state, DOT_NO_JOURNAL: 1, FORCE_COLOR: 1} {
        ^$nu.current-exe --no-config-file -I ($env.FILE_PWD) -c $call | complete
    } | ignore
    let record = $state | path join dotfiles crash.json
    assert not (open --raw $record | str contains (ansi escape)) "crash.json carries raw terminal escapes, which no JSON reader takes"
    let crash = open $record
    assert ($crash.cause.exit_code == 4 and $crash.cause.command == "sh -c 'echo the crash reason >&2; exit 4'") (
        $"crash cause: ($crash.cause | to nuon)"
    )
    let panic = open --raw (glob ($state | path join dotfiles runs *.jsonl) | first) | lines | each { from json } | where level == PANIC | first
    assert equal $panic.cause $crash.cause $"the PANIC record's cause differs from crash.json's: ($panic.cause | to nuon)"
    wants "panic line" $panic.msg ["`sh -c 'echo the crash reason >&2; exit 4'` exited 4" "crashing.nu:2"]
    let trace = with-env {XDG_STATE_HOME: $state, DOT_NO_JOURNAL: 1} {
        ^$nu.current-exe --no-config-file ($env.FILE_PWD | path join .. dot.nu) log $crash.run --trace
    }
    wants "trace" $trace ["probe" "! `sh -c 'echo the crash reason >&2; exit 4'` exited 4"]
    let guarded = {|command: string|
        let code = $"use cli.nu [guarded]; guarded ($command) --read-only { null }"
        with-env {XDG_STATE_HOME: $state, DOT_NO_JOURNAL: 1} { ^$nu.current-exe --no-config-file -I ($env.FILE_PWD) -c $code | complete }
    }
    do $guarded other | ignore
    assert ($record | path exists) "another command's clean run retired the probe's crash record"
    do $guarded probe | ignore
    assert not ($record | path exists) "the probe's clean run left its crash record"
}

# The reinstall's two failures: what dot status --brief said, and what the same failures say now.
export def reinstall-fixture [dir: path]: nothing -> record {
    let before = [
        ("failures: FAILURES.config from 2026-10-30 18:39, 32: dot secrets unlock: External command failed system layer: config base/apparmor "
            + "base/boot/sbctl base/fwupd base/lact base/networkmanager base/plymouth (+24 more)")
        "install pacman: the install pass failed"
    ]

    let file = $dir | path join yubikey.nu
    "export def yubikey-unlock [] {\n    if (^lsusb -d 1050: | complete).exit_code == 0 { print plugged }\n}\n" | save --force $file

    # PATH without lsusb, as on the fresh laptop
    let code = ($"use ($file | to nuon) [yubikey-unlock]; use cause.nu [cause-from-error cause-text failure-line]\n"
        + "with-env {PATH: []} { try { yubikey-unlock } catch {|e| "
        + "print (failure-line 'dot secrets unlock' null (cause-text (cause-from-error $e))) } }")
    let unlock = ^$nu.current-exe --no-config-file -I ($env.FILE_PWD) -c $code | str trim

    let missing = [
        [base/apparmor aa-enabled apparmor] [base/boot/sbctl sbctl sbctl] [base/fwupd fwupdmgr fwupd] [base/lact lact lact]
        [base/networkmanager nmcli networkmanager] [base/plymouth plymouth-set-default-theme plymouth]
    ] ++ (1..24 | each {|i| [$"desktop/m($i)" $"tool($i)" $"pkg($i)"] })

    assert equal ($missing | each { first } | uniq | length) 30 $"reinstall: the laptop had 30 failing modules, not ($missing | length)"
    let modules = $missing | each {|m|
        let output = $"setsid: failed to execute ($m.1): No such file or directory"
        let text = cause-text (cause-from-output $"($m.1) --version" 127 $output) | str replace "no package known" $m.2
        module-failure {id: $m.0, outcomes: [{ok: false, kind: exec, target: $"($m.1) setup", error: $text}], error: $text} system false
    }

    let output = ("resolving dependencies...\nwarning: cannot resolve \"libjcat\", a dependency of \"fwupd\"\n"
        + "error: failed to prepare transaction (could not satisfy dependencies)\n:: unable to satisfy dependency 'libjcat' required by fwupd\n")
    let install = pacman-failure "the install pass" [-Su --needed --noconfirm --ask 4 base linux sbctl fwupd] 1 $output
    let config = [$unlock ...$modules]

    {before: $before, config: $config, after_config: (failures-group $config), after_install: (failures-group [$install])}
}

def reinstall-cases [dir: path]: nothing -> nothing {
    let f = reinstall-fixture $dir
    wants "unlock" $f.after_config.0 ["dot secrets unlock: lsusb not installed (usbutils)" "yubikey.nu:2" $"fix: ($PACKAGES_FIX)"]
    wants "modules" $f.after_config.1 [
        "30 modules (base/apparmor base/boot/sbctl" "+24 more" "not installed: aa-enabled (apparmor), sbctl (sbctl)" $"fix: ($PACKAGES_FIX)"
    ]
    assert equal ($f.after_config | length) 2 $"reinstall config groups: ($f.after_config | to nuon)"
    assert (($f.config | length) > ($f.after_config | length)) "reinstall: grouping folded nothing"
    let file = $dir | path join FAILURES.config
    $f.config | str join "\n" | save --force $file
    let status = failures-reports [$file] | each { $"($in.check): ($in.text)" }
    assert equal ($status | length) 3 $"status lines: ($status | to nuon)"
    wants "status head" $status.0 ["FAILURES.config from" "31 failed" "dot log --trace"]
    wants "status groups" ($status | skip 1 | str join "\n") ["  dot secrets unlock: lsusb" "  30 modules (base/apparmor"]
    wants "install" $f.after_install.0 [
        "pacman the install pass: `pacman -Su --needed"
        "exited 1"
        "unable to satisfy dependency 'libjcat' required by fwupd"
        "fix: no repo has libjcat"
    ]
    let output = ("error: failed to prepare transaction (could not satisfy dependencies)\n"
        + ":: installing dotnet-runtime (11.0.1-1) breaks dependency 'dotnet-runtime-10.0' required by vintagestory\n")
    let breaks = pacman-failure "the install pass" [-Su --needed --noconfirm --ask 4] 1 $output
    wants "breaks" (failures-group [$breaks]).0 [
        "breaks dependency 'dotnet-runtime-10.0' required by vintagestory" "fix: the upgrade drops dotnet-runtime-10.0"
    ]
}

# A pacman files database of the test's own, holding one package: command-package asks it, never the machine's.
def files-db-seed [dir: path]: nothing -> path {
    let sync = $dir | path join pacman sync
    let package = $dir | path join pacman-src usbutils-018-1

    mkdir $sync $package
    "%NAME%\nusbutils\n\n%VERSION%\n018-1\n" | save ($package | path join desc)
    "%FILES%\nusr/\nusr/bin/\nusr/bin/lsusb\n" | save ($package | path join files)

    # pacman refuses an unsigned database of a repo wanting a signature (lsck0), so each gets the package
    for repo in (^pacman-conf --repo-list | lines) {
        ^tar --create --gzip --file ($sync | path join $"($repo).files") --directory ($package | path dirname) ($package | path basename)
    }

    assert (glob ($sync | path join *.files) | is-not-empty) $"files db: pacman-conf lists no repo, ($sync) answers nothing"
    $sync
}

def main [--show] {
    let dir = mktemp --directory --tmpdir dot-cause-test-XXXXXX
    $env.DOT_PACMAN_SYNC_DIR = files-db-seed $dir
    # command-package keeps its answers under the cache dir: the test's own, never the user's
    $env.XDG_CACHE_HOME = $dir | path join cache

    if $show {
        print (reinstall-fixture $dir | to yaml)
        rm --recursive --force $dir
        return
    }

    exec-cases $dir
    step-cases $dir
    caught-cases $dir
    wrapped-cases
    tty-cases $dir
    hint-cases
    group-cases
    reinstall-cases $dir
    crash-cases $dir
    rm --recursive --force $dir
}
