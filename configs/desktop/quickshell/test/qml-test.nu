# The qmltestrunner harness for the shell's JS and QML tests, and the sandboxed offscreen session a test shell runs in.

use std/assert
use ../../../../scripts/lib/checks.nu [sandbox-dirs env-args]

const RUNNER = "/usr/lib/qt6/bin/qmltestrunner"
const SHELL_OFFSCREEN = path self offscreen
# @RUN@: the session's runtime dir, gone with the test root; a killed bus never unlinks its socket file
const DBUS_SESSION_CONF = '<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:dir=@RUN@</listen>
  <auth>EXTERNAL</auth>
  <policy context="default">
    <allow send_destination="*"/>
    <allow receive_sender="*"/>
    <allow own="*"/>
  </policy>
</busconfig>
'
# a unix socket's path is cut at 107 bytes; the bus appends its own name to the runtime dir
const RUNTIME_DIR_LENGTH_MAX = 90

# Whether Qt 6's runner is installed; the qmltestrunner on PATH may be Qt 5's.
export def qml-test-available []: nothing -> bool { $RUNNER | path exists }

# Runs every TestCase of tests ({name: qml}) offscreen in one runner, in a temp dir, also an import path, that `stage`
# fills first with what the tests import; the runner's exit code and its whole output.
export def qml-test-run [tests: record, stage: closure]: nothing -> record<exit_code: int, output: string> {
    assert ($tests | is-not-empty) "qml-test-run: no TestCase, the runner would pass"
    assert ($tests | columns | all { $in =~ '^\w+$' }) $"qml-test-run: names that make no file: ($tests | columns | to nuon)"
    let dir = mktemp --directory

    # remove the temp dir whether the run succeeds or a step throws
    let outcome = try {
        do $stage $dir
        $tests | items {|name, text| $text | save ($dir | path join $"tst_($name).qml") }
        let run = with-env {QT_QPA_PLATFORM: offscreen} { ^$RUNNER -import $dir -input $dir } | complete
        {exit_code: $run.exit_code, output: ($run.stdout + $run.stderr)}
    } catch {|e| {failed: $e.msg} }

    rm --recursive --force $dir
    if ($outcome | get --optional failed) != null { error make {msg: $outcome.failed} }

    $outcome
}

def session-env [root: path]: nothing -> list<string> {
    let paths = sandbox-dirs $root
    assert ($DBUS_SESSION_CONF | str contains "@RUN@") "session-env: the bus would listen outside the sandbox"
    let socket_dir = $paths.XDG_RUNTIME_DIR
    assert (($socket_dir | str length) <= $RUNTIME_DIR_LENGTH_MAX) $"session-env: no socket fits below ($socket_dir)"
    $DBUS_SESSION_CONF | str replace "@RUN@" $paths.XDG_RUNTIME_DIR | save --force ($root | path join dbus.conf)

    $paths | insert PATH ($env.PATH | str join ":") | insert LANG C.UTF-8 | insert QT_QPA_PLATFORM offscreen
    | insert GIO_USE_VFS local | insert GVFS_DISABLE_FUSE 1 | env-args
}

# offscreen, offline, on a bus with no activatable services, every process gone with the first one's pid namespace
export def session-run [root: path, wait: duration, command: list<string>]: nothing -> record {
    assert ($command | is-not-empty) "session-run: a session without a program"
    assert ($wait >= 1sec) $"session-run: timeout reads ($wait) as no limit or an instant kill"
    (^env -i ...(session-env $root) timeout ($wait / 1sec | into string)
        unshare --user --map-current-user --net --pid --fork --kill-child
        dbus-run-session $"--config-file=($root | path join dbus.conf)" -- ...$command) | complete
}

# The tree as a test shell offscreen Qt can load: PanelWindow shadowed by offscreen/'s, whose import follows the file's
# last, and the layer-shell attachments a FloatingWindow cannot take dropped.
export def shell-offscreen-build [tree: path, shell: path]: nothing -> nothing {
    assert (not ($shell | path exists)) $"shell-offscreen-build: cp would put the tree inside ($shell)"
    assert ($tree | path join shell.qml | path exists) $"shell-offscreen-build: ($tree) is no shell"
    ^cp --recursive $tree $shell
    ^cp --recursive $SHELL_OFFSCREEN ($shell | path join offscreen)

    glob ($shell | path join **/*.qml) | where {|file| (open --raw $file) =~ 'PanelWindow \{|WlrLayershell\.' } | each {|file|
        let source = open --raw $file | lines | where $it !~ '^\s*WlrLayershell\.\w+:'
        let up = $file | path dirname | path relative-to $shell | path split | each { ".." } | append offscreen | path join
        let last = $source | enumerate | where item =~ '^import ' | last | get index
        $source | insert ($last + 1) $'import "($up)"' | str join "\n" | save --force $file
    } | ignore
    let attached = glob ($shell | path join **/*.qml) | where {|file| (open --raw $file) =~ '(?m)^\s*WlrLayershell\.\w+:' }
    assert ($attached | is-empty) $"shell-offscreen-build: a window that cannot load: ($attached | to nuon)"
}
