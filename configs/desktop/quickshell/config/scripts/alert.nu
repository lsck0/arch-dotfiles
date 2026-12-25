#!/usr/bin/env -S nu --no-config-file
# hand-dismissed alert card, a notification when the shell cannot show it; kind: reminder (snooze)

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join lib shell.nu) [SHELL_CONFIG action-notify shell-call sounds-on]

const SOUND_DIR = "sounds"
const SOUND_FALLBACK = "reminder"
const GLYPH_BELL = "\u{F0020}"
const SOUND_TIMEOUT = "3s"
# NotificationLogic.js ALERT_APP: kept in history and, critical, shown through dnd until dismissed
const FALLBACK_APP = "alert"

# payload: {title, body, glyph, kind, message} as one json argv word; a free-text word could start with '-', a flag
def main [payload?: string] {
    let fields = if $payload == null { {} } else { $payload | from json }
    assert (($fields | describe -d).type == record) $"alert: the payload is no record: ($payload)"
    let text = {|key, fallback| $fields | get -o $key | default $fallback | into string }

    let title = do $text title "Reminder"
    let body = do $text body ""
    let glyph = do $text glyph $GLYPH_BELL
    let kind = do $text kind ""
    assert ($kind !~ '[/.]') $"alert: kind '($kind)' names a sound file, not a path"
    let snooze_message = do $text message ""

    let payload = {title: $title, body: $body, glyph: $glyph, kind: $kind, message: $snooze_message} | to json -r
    let summoned = shell-call shell summon panel.alert $payload | complete
    let shown = ($summoned.stdout | str trim) == "ok" or (
        try { action-notify $glyph $title $body --app $FALLBACK_APP --urgency critical; true } catch { false }
    )

    # foreground: the systemd unit kills background children on exit
    let cue = $SHELL_CONFIG | path join $SOUND_DIR $"(if $kind == "" { $SOUND_FALLBACK } else { $kind }).oga"
    if ($cue | path exists) and (sounds-on) { ^timeout $SOUND_TIMEOUT pw-play --media-role Notification $cue | complete | ignore }

    # neither card nor notification: the caller keeps what it would have shown (reminder.nu rearms it)
    if not $shown {
        print --stderr $"alert not shown, no shell card and no notification: ($title)"
        exit 1
    }
}
