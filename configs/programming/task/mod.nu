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
const UDA = ($nu.home-dir | path join .config bugwarrior uda.taskrc)

def secret-read [file: path]: nothing -> string {
    open --raw $file | str trim --right
}

# The live file as it is, empty when there is none: what a config keeps while its secrets are locked.
def file-kept [file: path]: nothing -> string {
    if ($file | path exists) { open --raw $file } else { "" }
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
        if (profile-has secrets) { log-warn $"task: no readable ($id | path relative-to $env.DOTFILES) or ($secret | path relative-to $env.DOTFILES), keeping the sync config as it is" }
        file-kept ($nu.home-dir | path join $SYNC_RC)
    }
}

def calendar-text []: nothing -> string {
    let env_file = secret-path keys calendar desktop.env
    if (secret-is-plaintext $env_file) { open --raw $env_file } else { file-kept ($nu.home-dir | path join $CALENDAR_ENV) }
}

export def link [cfg: record] {
    let sync = sync-text $cfg
    let calendar = calendar-text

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
