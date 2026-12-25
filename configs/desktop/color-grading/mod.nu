use module.nu *
use std/assert

export const meta = {packages: {pacman: [python]}}

export const options = {
    preset: {
        type: string
        default: warm-contrast
        choices: [off warm-contrast reading grayscale]
        doc: "Preset before the toggle first picks one (warm-contrast: 6000 K, more contrast; off: the output untouched)"
        label: "Starting preset"
        group: appearance
        scope: user
    }
    nightlight_schedule: {
        type: string
        default: "off"
        pattern: '^(off|sun|([01][0-9]|2[0-3]):[0-5][0-9]-([01][0-9]|2[0-3]):[0-5][0-9])$'
        doc: ("When night light turns itself on and off: off (only by hand), sun (sunset to sunrise at the weather "
            + "location), or HH:MM-HH:MM; a switch by hand holds until the next change")
        label: "Night light schedule"
        scope: user
    }
}

const UNIT = "color-grading.service"
const SCHEDULE_UNIT = "color-grading-schedule.service"
const SCRIPT = path self scripts/color-grading.py

export def link [cfg: record] {
    let script_hash = open --raw $SCRIPT | hash sha256
    # the script takes no preset file as default; the toggle owns the file once it exists
    let preset_file = xdg state color-grading preset

    let presets = open --raw $SCRIPT | parse --regex 'Preset\(\s*"(?<name>[a-z-]+)"' | get name | sort
    assert equal ($options.preset.choices | sort) $presets "color-grading: the option's choices are not the script's PRESETS"
    assert ($UNIT != $SCHEDULE_UNIT) "color-grading: the schedule's restart would hit the daemon"

    [
        (if $cfg.preset != warm-contrast {
            # the daemon rereads its state files only on SIGHUP
            (exec color-grading-preset [sh -c 'mkdir -p "${0%/*}" && printf "%s\n" "$1" > "$0"' $preset_file $cfg.preset] --creates $preset_file
                --then (unit-restart $UNIT --reload --if-running))
        })
        (unit-file $"services/($UNIT)" --values {DOTFILES: $env.DOTFILES} --enable --then (unit-restart $UNIT))
        # the daemon runs the script live from $DOTFILES: a script edit the running copy would miss restarts it
        (file-text (xdg state color-grading script-hash) $"($script_hash)\n" --generated --then (unit-restart $UNIT))
        # toggle-nightlight.nu schedule reads it at each run and arms a timer to the next change
        (unit-file $"services/($SCHEDULE_UNIT)" --values {DOTFILES: $env.DOTFILES} --enable)
        (file-text (xdg state color-grading schedule) $"($cfg.nightlight_schedule)\n" --generated --then (unit-restart $SCHEDULE_UNIT))
    ]
}
