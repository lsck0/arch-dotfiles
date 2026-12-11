# The qmltestrunner harness for the shell's JS and QML tests.

const RUNNER = "/usr/lib/qt6/bin/qmltestrunner"

# Runs every TestCase of tests ({name: qml}) offscreen in one runner, in a temp dir, also an import path, that `stage`
# fills first with what the tests import; the runner's exit code and its whole output.
export def qml-test-run [tests: record, stage: closure]: nothing -> record<exit_code: int, output: string> {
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
