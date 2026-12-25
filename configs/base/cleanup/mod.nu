use std/assert
use module.nu *

export const options = {
    journal_max_use: {
        type: string
        default: "1G"
        doc: "Total disk space the systemd journal may keep, journald.conf(5) size syntax"
        label: "Max journal size"
    }
    journal_retention: {
        type: string
        default: "3month"
        doc: "Age past which journal entries are dropped even with space left, journald.conf(5) MaxRetentionSec"
        label: "Journal retention"
    }
    nix_gc_days: {
        type: int
        default: 30
        doc: "Age in days past which the weekly nix-gc deletes old generations"
        label: "Nix garbage age (days)"
        min: 1
        max: 365
    }
}

# fetch.nu touches a blob on reuse, so the age counts from the last apply that needed it
const FETCH_CACHE_AGE = "60d"

# poetry keeps every wheel it ever resolved (torch and cuda ones at 0.5 GB each) and never prunes; a plain download
# cache with no index, so an aged file only costs its re-download
const POETRY_CACHE_AGE = "30d"

# perf's build-id cache (PERF_BUILDID_DIR, base/xdg) copies every binary perf record saw, /tmp builds included
const PERF_CACHE_AGE = "30d"

# tmpfiles deletes whatever is older than the age under dir
def fetch-cache-rule [dir: string]: nothing -> string {
    assert ($dir | str starts-with "/") $"cleanup: ($dir) is relative"
    assert equal ($dir | path basename) fetch $"cleanup: ($dir) is not the fetch cache"
    $"e ($dir) - - - ($FETCH_CACHE_AGE)\n"
}

export def system [cfg: record] {
    let journal = {MAX_USE: $cfg.journal_max_use, RETENTION: $cfg.journal_retention}
    let conf = open --raw config/journald-size.conf
    assert ($journal | columns | all {|key| $conf | str contains $"@($key)@" }) "cleanup: journald-size.conf leaves an option out"

    [
        (file-render config/journald-size.conf /etc/systemd/journald.conf.d/00-size.conf $journal
            --then (unit-restart systemd-journald.service))
        # read by rootless podman too; a container already created keeps the driver it was made with
        (file-copy config/containers-log.conf /etc/containers/containers.conf.d/10-log.conf)
        (file-text /etc/tmpfiles.d/dotfiles-fetch.conf (fetch-cache-rule (cache-dir fetch)))
    ]
}

export def link [cfg: record] {
    let ages = [$FETCH_CACHE_AGE $POETRY_CACHE_AGE $PERF_CACHE_AGE]
    # an age of 0 empties the cache at every tmpfiles run
    assert ($ages | all { $in =~ '^[1-9]\d*d$' }) $"cleanup: an age that is no number of days: ($ages | str join ' ')"
    assert ($cfg.nix_gc_days >= 1) $"cleanup: nix-gc after ($cfg.nix_gc_days) days deletes the current generation's rollbacks"
    assert ((xdg cache debug) != (xdg cache)) "cleanup: perf's rule would age the whole cache dir"
    [
        (link-commands scripts/home-sweep.nu)
        (file-text (xdg config user-tmpfiles.d dotfiles-fetch.conf) (fetch-cache-rule (cache-dir fetch)))
        (file-text (xdg config user-tmpfiles.d poetry-cache.conf) $"e (xdg cache pypoetry) - - - ($POETRY_CACHE_AGE)\n")
        (file-text (xdg config user-tmpfiles.d perf-cache.conf) $"e (xdg cache debug) - - - ($PERF_CACHE_AGE)\n")
        (unit-timer home-sweep.timer "Weekly home directory log sweep" --service
            --calendar weekly --delay 1h --enable --now)
        (if (command-exists nix-collect-garbage) {
            [
                (unit-timer nix-gc.timer "Weekly nix store garbage collection" --service --values {DAYS: $cfg.nix_gc_days}
                    --calendar weekly --delay 1h --enable --now)
            ]
        })
    ]
}
