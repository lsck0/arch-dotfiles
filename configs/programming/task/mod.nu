use std/assert
use module.nu *

export const meta = {packages: {pacman: [taskwarrior-tui timew]}}

export const options = {
    sync_url: {
        type: string?
        default: null
        doc: "The taskchampion server every replica syncs with as the one client of configs/secrets/keys/taskwarrior-*; none: no sync"
        label: "Sync server"
        scope: user
    }
    recurrence: {
        type: bool
        default: true
        doc: "This replica creates the instances of recurring tasks; one per sync, or each adds its own copy (task-sync(5))"
        label: "Create recurring tasks"
    }
    sync_interval_min: {
        type: int
        default: 30
        doc: "Minutes between the timer's syncs; a divisor of 60, so the steps within each hour are even"
        label: "Sync interval (min)"
        choices: [1 2 3 4 5 6 10 12 15 20 30]
    }
    week_start: {type: string, default: Monday, doc: "First day of the week", label: "Week starts", choices: [Monday Sunday], scope: user}
    date_format: {type: string, default: d.m.y, doc: "Taskwarrior date format of input, reports and annotations", label: "Date format", scope: user}
}

const HOOK = "/usr/share/doc/timew/ext/on-modify.timewarrior"
const SYNC_RC = ".config/task/sync.taskrc"
# CALENDAR_FEED (the homelab calendar feed dir), read by task-calendar.nu
const CALENDAR_ENV = ".config/task/calendar.env"
# config/taskrc's include of programming/bugwarrior's UDAs
export const UDA = ($nu.home-dir | path join .config bugwarrior uda.taskrc)

def secret-read [file: path]: nothing -> string {
    assert (secret-is-plaintext $file) $"task: ($file) is locked, its ciphertext would go into the config"
    let value = open --raw $file | str trim --right
    assert ($value !~ '\n') $"task: ($file) holds several lines, each would be a setting of its own"
    $value
}

# Taskwarrior refuses a missing include, so the file always exists.
def sync-text [cfg: record]: nothing -> string {
    if $cfg.sync_url == null { return "" }
    let id = secret-path keys taskwarrior-client-id
    let secret = secret-path keys taskwarrior-encryption-secret

    if (secret-is-plaintext $id) and (secret-is-plaintext $secret) {
        [
            $"sync.server.url=($cfg.sync_url)"
            $"sync.server.client_id=(secret-read $id)"
            $"sync.encryption_secret=(secret-read $secret)"
            ...(if $cfg.recurrence { [] } else { [recurrence=off] })
        ] | to text
    } else {
        if (profile-has secrets) {
            let files = [$id $secret] | path relative-to $env.DOTFILES | str join " or "
            log-warn $"task: no readable ($files), keeping the sync config as it is"
        }
        file-raw ($nu.home-dir | path join $SYNC_RC)
    }
}

def calendar-text []: nothing -> string {
    let env_file = secret-path keys calendar desktop.env
    if (secret-is-plaintext $env_file) { open --raw $env_file } else { file-raw ($nu.home-dir | path join $CALENDAR_ENV) }
}

export def link [cfg: record] {
    let sync = sync-text $cfg
    let calendar = calendar-text

    let includes = open --raw config/taskrc | lines | parse "include {file}" | get file
    assert ($"~/($SYNC_RC)" in $includes) $"task: taskrc never reads ($SYNC_RC)"
    assert (($UDA | str replace $nu.home-dir "~") in $includes) $"task: taskrc never reads ($UDA)"
    assert equal ($includes | uniq) $includes "task: taskrc includes a file twice"
    (assert (open --raw scripts/task-calendar.nu | str contains ($CALENDAR_ENV | path split | str join " "))
        $"task: task-calendar.nu reads another file than ($CALENDAR_ENV)")
    # taskwarrior picks a hook's event from its file name
    assert ($HOOK | path basename | str starts-with "on-modify") $"task: ($HOOK) never runs on a change"
    assert (60 mod $cfg.sync_interval_min == 0) $"task: ($cfg.sync_interval_min) min does not divide the hour, one gap would be shorter"

    # taskrc refuses a missing include: an empty unmanaged uda.taskrc stands in while programming/bugwarrior is off
    [
        (file-render config/taskrc (xdg config task taskrc) {DATE_FORMAT: $cfg.date_format, WEEK_START: $cfg.week_start})
        (files-into (xdg config task) config/wal.theme)
        (exec task-uda-placeholder [install -D -m 644 /dev/null $UDA] --creates $UDA)
        (if ($HOOK | path exists) { file-copy $HOOK ($nu.home-dir | path join .task hooks on-modify.timewarrior) --mode 755 })
        (file-text ($nu.home-dir | path join $SYNC_RC) $sync --mode 600)
        (if ($calendar | is-not-empty) { file-text ($nu.home-dir | path join $CALENDAR_ENV) $calendar --mode 600 })
        (link-commands scripts/task-calendar.nu scripts/task-dashboard.nu scripts/taskwarrior-init.nu)
        (if ($sync | is-not-empty) {
            [
                (unit-file services/task-sync.service)
                (unit-file services/task-sync.timer --values {SYNC_INTERVAL_MIN: $cfg.sync_interval_min} --enable --now)
            ]
        })
    ]
}
