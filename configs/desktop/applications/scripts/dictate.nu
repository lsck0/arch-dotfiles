#!/usr/bin/env -S nu --no-config-file
# SUPER+ALT+v: the first press records the default microphone, the second transcribes it with whisper.cpp and types it.

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib state.nu) [unit-active xdg]

const UNIT = "dictation-record"
# programming/nvim's model pin; its mod.nu fetches the file it names into the XDG data dir
const MODEL_PIN = $REPO | path join configs programming nvim config whisper-model.json
# desktop/applications' dictation_language, written by its mod.nu; auto before the first apply
const LANGUAGE_DEFAULT = "auto"
const TAG = "string:x-canonical-private-synchronous:dictation"
const GLYPH = "\u{f036c}"
# whisper takes 16 kHz mono
const RATE_HZ = "16000"
const RECORD_MAX_SEC = "600"
# a header-only wav: nothing was recorded
const WAV_HEADER = 44b

def notify [title: string, body: string = ""]: nothing -> nothing {
    ^notify-send -a dictation -u low -h $TAG -h $"string:lsck0-glyph:($GLYPH)" -- $title $body | complete | ignore
}

def language []: nothing -> string {
    let file = xdg config dotfiles dictation-language
    if ($file | path exists) { open --raw $file | str trim } else { $LANGUAGE_DEFAULT }
}

def wav []: nothing -> path { $env.XDG_RUNTIME_DIR | path join dictation.wav }

def recording []: nothing -> bool {
    unit-active --user $"($UNIT).service"
}

def start []: nothing -> nothing {
    rm --force (wav)
    # its own unit: the recorder outlives this script, and a SIGINT stop lets pw-record finish the wav header
    let properties = [-p KillSignal=SIGINT -p OnFailure= -p $"RuntimeMaxSec=($RECORD_MAX_SEC)"]
    let recorder = [pw-record --rate $RATE_HZ --channels 1 --format s16 (wav)]
    let run = ^systemd-run --user --quiet --collect $"--unit=($UNIT)" ...$properties ...$recorder | complete
    if $run.exit_code != 0 { return (notify "Dictation failed" $"the recorder did not start: ($run.stderr | str trim)") }
    notify "Dictation" "listening, SUPER+ALT+v again to type it"
}

def finish []: nothing -> nothing {
    if (recording) { ^systemctl --user stop $"($UNIT).service" }

    let model = xdg data whisper-cpp (open $MODEL_PIN | get file)
    if not ($model | path exists) { return (notify "Dictation failed" $"no whisper model at ($model)") }
    if not ((wav) | path exists) { return (notify "Dictation failed" "nothing was recorded") }

    # a per-run name: a press during transcription must not see the wav as capped and transcribe it twice
    let take = $env.XDG_RUNTIME_DIR | path join $"dictation-($nu.pid).wav"
    mv --force (wav) $take
    notify "Dictation" "transcribing"

    let run = ^whisper-cli -m $model -f $take -l (language) -nt -np | complete
    rm --force $take

    if $run.exit_code != 0 {
        let reason = $run.stderr | lines | str trim | where $it != "" | last 1 | str join
        return (notify "Dictation failed" $"whisper-cli exited ($run.exit_code): ($reason)")
    }

    let text = $run.stdout | lines | str trim | where $it != "" | str join " " | str replace --all --regex '\s+' " "

    if $text == "" or $text =~ '^\[[A-Z_ ]+\]$' {
        return (notify "Dictation" "heard nothing")
    }

    let typed = ^wtype -- $text | complete
    if $typed.exit_code != 0 { return (notify "Dictation failed" $"not typed \(($typed.stderr | str trim)\): ($text)") }
    notify "Dictated" $text
}

def main []: nothing -> nothing {
    # past RuntimeMaxSec the unit stopped on its own and the wav is finished: type it, never record over it
    let capped = ((wav) | path exists) and (ls (wav) | get 0.size) > $WAV_HEADER
    if (recording) or $capped { finish } else { start }
}
