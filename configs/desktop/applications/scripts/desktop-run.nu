#!/usr/bin/env -S nu --no-config-file
use std/assert

const USAGE = "usage: desktop-run [options] -- <command...>"
const EXIT_USAGE = 2
const EXIT_INTERRUPTED = 130
const OPEN_TRIES = 120
const NOTIFY_EARLY = 5sec
const NOTIFY_LINES = 5
# words ahead of the program itself, skipped for its title
const PREFIX_WORDS = [sudo env]
const ENV_ASSIGNMENT = '^[A-Za-z_][A-Za-z0-9_]*='

def --wrapped zenity-ask [...args: string]: nothing -> any {
    assert ($args | any { str starts-with "--title=" }) "desktop-run: a dialog that names no program"
    let out = ^zenity ...$args | complete
    if $out.exit_code != 0 { null } else { $out.stdout | str trim --right --char "\n" }
}

def picked [pick: string, title: string]: nothing -> any {
    let answer = match $pick {
        file => (zenity-ask --file-selection $"--title=($title): open")
        files => (zenity-ask --file-selection --multiple "--separator=\n" $"--title=($title): open")
        dir => (zenity-ask --file-selection --directory $"--title=($title): folder")
        _ => { error make {msg: $"desktop-run: no picker for ($pick)"} }
    }
    if $answer == null { null } else { $answer | lines }
}

def asked [prompt: string, title: string]: nothing -> any {
    let answer = if (is-terminal --stdin) {
        try { input $"($prompt): " } catch { null }
    } else {
        zenity-ask --entry $"--title=($title)" $"--text=($prompt)"
    }
    if ($answer | is-empty) { null } else { [$answer] }
}

def open-when-up [url: string]: nothing -> nothing {
    assert ($url =~ '^https?://') $"desktop-run: curl cannot probe ($url)"
    job spawn {
        for _ in 1..$OPEN_TRIES {
            if (^curl -fso /dev/null --max-time 1 $url | complete).exit_code == 0 {
                ^xdg-open $url o+e>| ignore
                return
            }
            sleep 1sec
        }
    } | ignore
}

# Runs a launcher entry's command: a pick appended, sudo unless in --group, a failure held or notified (--notify).
def main [
    ...command: any  # any: nu parses a bare true or 3 as a bool or number, a string type would reject it
    --file, --files, --dir
    --ask: string
    --in-dir
    --cd: string
    --open: string
    --group: string
    --hold
    --notify
]: nothing -> nothing {
    let command = $command | each { into string }

    if ($command | is-empty) or ([$file $files $dir] | where $it | length) > 1 {
        print --stderr $USAGE
        exit $EXIT_USAGE
    }

    assert (not $in_dir or $cd == null) $"desktop-run: --in-dir would drop --cd ($cd)"
    assert (not $hold or not $notify) "desktop-run: --hold keeps a terminal open, --notify is for an entry without one"
    assert ($group == null or $command.0 != sudo) $"desktop-run: --group ($group) decides on sudo, the command brings its own"
    # run-external takes a program first: an assignment goes through env
    assert ($command.0 !~ $ENV_ASSIGNMENT) $"desktop-run: ($command.0) in front of the program"

    let pick = if $file { "file" } else if $files { "files" } else if $dir { "dir" }
    let title = $command | skip while {|c| $c in $PREFIX_WORDS or $c =~ $ENV_ASSIGNMENT } | get --optional 0 | default $command.0
        | path basename
    assert ($pick == null or $ask == null) $"desktop-run: --($pick) would drop --ask ($ask)"
    assert ($title not-in ["" "." "/"]) $"desktop-run: no program name in ($command.0)"
    let extra = if $pick != null { picked $pick $title } else if $ask != null { asked $ask $title } else { [] }

    if $extra == null { return }
    if $in_dir {
        let workdir = zenity-ask --file-selection --directory $"--title=($title): run in"
        if $workdir == null { return }
        cd $workdir
    } else if $cd != null {
        mkdir $cd
        cd $cd
    }

    if $open != null { open-when-up $open }

    assert ($group != "") "desktop-run: --group without a name asks for sudo every time"
    let sudo = $group != null and $group not-in (^id -nG | complete | get stdout | str trim | split row " ")
    let command = (if $sudo { [sudo] } else { [] }) ++ $command ++ $extra

    if $notify and not (is-terminal --stdin) {
        let started = date now
        let tailfile = mktemp --tmpdir "desktop-run-XXXXXX"

        # the last stderr lines are saved: a failing command's error drops the pipeline's value
        let exit_code = try {
            run-external ...$command e>| lines | each {|line| print --stderr $line; $line }
            | last $NOTIFY_LINES | save --force $tailfile
            0
        } catch {|err| $err.exit_code? | default 1 }

        let stderr_tail = open --raw $tailfile | str trim
        rm --force $tailfile
        let early = ((date now) - $started) < $NOTIFY_EARLY

        if $exit_code != 0 or ($early and ($stderr_tail | is-not-empty)) {
            try { ^notify-send -a $title $"($title) did not start" $stderr_tail }
        }

        exit $exit_code
    }

    let status = try { run-external ...$command; 0 } catch { $env.LAST_EXIT_CODE }

    if (is-terminal --stdin) and ($hold or ($status != 0 and $status != $EXIT_INTERRUPTED)) {
        print $"\n[($title) exited with ($status), any key closes]"
        try { input listen --types [key] | ignore }
    }

    exit $status
}
