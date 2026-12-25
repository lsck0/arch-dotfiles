#!/usr/bin/env -S nu --no-config-file
# End of a watched install chain: probes, dot status, backup roundtrip, logs to the watcher, then the verdict beacon.

use stage.nu [STAGE_STATE_DIR STAGE_STOPPED STAGE_REPORT STAGE_LUKS_DEVICE REPORT_CHANNEL report-beacon-send]
use invariants.nu [invariants-load]
use state.nu [file-trim text-render]
use homelab.nu [homelab-subnet-glob]
use ../../platforms/homelab.nu [HOMELAB]
use std/assert

const OUT = "/tmp/dotfiles-report"
const REPORT_ARCHIVE = $OUT + ".tgz"
const REPORT_UPLOAD_TIMEOUT_S = 120
# who decides whether the guest gets out: tor, the router table, portmaster, the resolver, the persona dispatcher
const NETWORK_UNITS = [tor tor-router portmaster portmaster-bypass fw-egress systemd-resolved NetworkManager-dispatcher]
const NETWORK_STATE = "{ resolvectl status; cat /etc/resolv.conf; ip route; nft list ruleset; } 2>&1"
# what the guest reaches: a name lookup, then https, each line on its own even when one fails
const REACH_PROBE = (
    "a=$(getent ahostsv4 archlinux.org | head -n 1); echo \"dns: ${a:-no answer}\"; "
    + "curl -s -o /dev/null -m 20 -w 'https: %{http_code} %{errormsg}\n' https://archlinux.org"
)

# --stopped: the chain stopped before config, so the verdict is chain-fail however the report itself went
def main [user: string, checkout: path, --stopped]: nothing -> nothing {
    assert ($user != "") "stage-report: a report for no user"
    assert ($checkout | str starts-with "/") $"stage-report: ($checkout) depends on the working directory"
    let url = open --raw $STAGE_REPORT | str trim
    let ok = try { report $user $checkout $url $stopped; true } catch {|e| print --stderr $"stage-report: ($e.msg)"; false }
    let verdict = if $ok and not $stopped { 'chain-done' } else { 'chain-fail' }
    channel-archive-send
    report-beacon-send $url $verdict
}

# The archive as one base64 line ahead of the verdict; the watcher reads both off the channel's host file.
def channel-archive-send []: nothing -> nothing {
    if not ($REPORT_CHANNEL | path exists) { return }
    let archive = if ($REPORT_ARCHIVE | path exists) { open --raw $REPORT_ARCHIVE | encode base64 } else { "" }
    assert ($archive !~ '\s') "channel-archive-send: the watcher reads the archive as one line of one word"
    $"logs.tgz ($archive)\n" | ^tee $REPORT_CHANNEL | complete | ignore
}

def report-save [name: string]: any -> nothing {
    let content = $in
    assert ($name !~ '/|^$') $"report-save: '($name)' is no file's name"
    assert (($OUT | path type) == "dir") $"report-save: ($name) before ($OUT) was made"
    $content | save --force ($OUT | path join $name)
}

def shell-stdout [command: string]: nothing -> string {
    assert ($command != "") "shell-stdout: no command"
    ^bash -c $command | complete | get stdout
}

# The invariants' probes as key=value lines. Runs before portmaster stops, so the mirror probe sees what the machine's
# own firewall lets out.
def report-facts [user: string, checkout: path]: nothing -> list<string> {
    # the lab's arch mirror's root, which answers only from the lab
    let lab_mirror = $HOMELAB.mirror.arch | url parse | select scheme host port | insert path "/" | url join
    let lsck0 = $HOMELAB.mirror.lsck0 | url parse

    let values = {
        USER: $user
        LUKS: (file-trim $STAGE_LUKS_DEVICE)
        CHECKOUT: $checkout
        LAB_MIRROR: $lab_mirror
        LSCK0_MIRROR: ($lsck0 | select scheme host port | insert path "/" | url join)
        LSCK0_HOST: $lsck0.host
        LAB_GLOB: ($HOMELAB.subnets | each { homelab-subnet-glob $in } | str join "|")
    }

    let empty = $values | reject LUKS | items {|name, value| if $value == "" { $name } } | compact
    assert ($empty | is-empty) $"report-facts: the probes get no ($empty | str join ', ')"

    let invariants = invariants-load
    assert ($invariants | is-not-empty) "report-facts: no invariant to probe"
    assert ($invariants | all { $in.key =~ '^\w+$' }) $"report-facts: no key=value line for one of ($invariants.key | str join ', ')"
    assert (($invariants.key | uniq | length) == ($invariants | length)) "report-facts: two invariants of one key"

    $invariants | each {|invariant|
        let probe = $invariant.probe | text-render $values
        $"($invariant.key)=(shell-stdout $probe | str trim)"
    }
}

# Stops portmaster, which blocks the guest's requests to the watcher; only a watched install gets here. Returns what
# the reach probe saw before and after, which tells portmaster apart from tor or the route.
def portmaster-stop []: nothing -> string {
    let with_portmaster = shell-stdout $REACH_PROBE
    assert ($with_portmaster | str contains "dns:") $"portmaster-stop: the reach probe said nothing of dns: ($with_portmaster)"

    do { ^systemctl stop portmaster.service } | complete | ignore
    # its stop hands resolved back its DoT with a restart that does not wait
    let without_portmaster = shell-stdout $"sleep 2; ($REACH_PROBE)"

    $"# reach with portmaster\n($with_portmaster)# reach without portmaster\n($without_portmaster)"
}

# dot status and the backup roundtrip, run as the user in the checkout; returns the roundtrip's verdict.
def report-dot [user: string, checkout: path]: nothing -> string {
    assert ($user != "") "report-dot: runuser would log in nobody"
    assert ($checkout | path join scripts dot.nu | path exists) $"report-dot: ($checkout) is no checkout"
    let as_user = {|command| ^runuser -l $user -c $'cd "$1" && ($command)' sh $checkout | complete }

    let status = do $as_user "nu --no-config-file scripts/dot.nu status --json"
    $status.stdout | report-save status.json
    $status.stderr | report-save status.log

    let roundtrip = do $as_user "nu --no-config-file scripts/dot.nu internal backup --roundtrip"
    $roundtrip.stdout + $roundtrip.stderr | report-save backup-roundtrip.log

    if $roundtrip.exit_code == 0 { 'ok' } else { 'fail' }
}

def report-journals []: nothing -> nothing {
    assert (($STAGE_STATE_DIR | path expand) != ($OUT | path expand)) $"report-journals: the chain's log lies in ($OUT) already"
    cp ($STAGE_STATE_DIR | path join log) ($OUT | path join stage.log)
    ^journalctl -u dotfiles-stage.service --no-pager -o short-iso | report-save stage-journal.log
    ^journalctl -b -p warning --no-pager -o short-iso | report-save config-boot-warnings.log

    let unit_flags = $NETWORK_UNITS | each { [-u $in] } | flatten
    ^journalctl -b --no-pager -o short-iso ...$unit_flags | complete | get stdout | report-save network-journal.log

    shell-stdout "cat /etc/issue.d/*.issue" | report-save issue.log
}

# The checkout's FAILURES files and logs, at their paths in the checkout.
def report-checkout-logs [checkout: path]: nothing -> nothing {
    assert ($checkout | str starts-with "/") $"report-checkout-logs: ($checkout) depends on the working directory"
    let logs = do { cd $checkout; glob "{FAILURES.*,**/*.log}" --exclude [**/.git/**] }

    for log in $logs {
        let dest = $OUT | path join ($log | path relative-to $checkout)
        assert ($dest | str starts-with $"($OUT)/") $"report-checkout-logs: ($log) would land at ($dest)"
        mkdir ($dest | path dirname)
        cp $log $dest
    }
}

def report [user: string, checkout: path, url: string, stopped: bool]: nothing -> nothing {
    assert ($OUT | str starts-with "/tmp/") $"report: ($OUT) is deleted first"
    assert (not ($checkout | path join "" | str starts-with $"($OUT)/")) $"report: ($checkout) would go with ($OUT)"
    assert (not ($REPORT_ARCHIVE | str starts-with $"($OUT)/")) $"report: ($REPORT_ARCHIVE) would hold itself"
    rm --recursive --force $OUT
    mkdir $OUT

    let facts = report-facts $user $checkout
    assert ($facts | is-not-empty) "report: no fact to judge the chain by"
    let reach = portmaster-stop
    let roundtrip = report-dot $user $checkout

    let chain_stopped = if $stopped and ($STAGE_STOPPED | path exists) { 'yes' } else { 'no' }
    $facts
        | append [$"backup_roundtrip=($roundtrip)" $"chain_stopped=($chain_stopped)"]
        | to text
        | report-save verify.log
    $reach + (shell-stdout $NETWORK_STATE) | report-save network.log
    report-journals
    report-checkout-logs $checkout

    ^tar -czf $REPORT_ARCHIVE -C $OUT .
    ^curl -s -m $REPORT_UPLOAD_TIMEOUT_S -T $REPORT_ARCHIVE $"($url)/logs.tgz" | complete | ignore
}
