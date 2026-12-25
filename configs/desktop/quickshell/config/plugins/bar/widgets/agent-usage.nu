#!/usr/bin/env -S nu --no-config-file

const HERE = path self | path expand | path dirname
use std/assert
use ($HERE | path join ../../../scripts/lib/shell.nu) [dotfiles-repo prefs-load]

const SCRIPT_RELATIVE = "configs/programming/trmnl-claude/scripts/trmnl-claude.nu"
const TIMEOUT = "60s"
const TIMEOUT_EXIT_CODE = 124

def main [] {
    let script = dotfiles-repo | path join $SCRIPT_RELATIVE
    let claude = [($nu.home-dir | path join .claude) ($nu.home-dir | path join .config claude)] | any { path exists }

    if not $claude or not ($script | path exists) {
        print "{}"
        return
    }

    # agent_usage_limits in mod.nu, through prefs.json: off, the script skips the rate-limit request on the Claude plan
    let wanted = prefs-load | get --optional agentLimits
    assert (($wanted | describe) in [bool nothing]) $"agent-usage: prefs.json holds agentLimits ($wanted | to nuon), no switch"
    let limits = $wanted != false
    let done = ^timeout $TIMEOUT $script --dry-run ...(if $limits { [] } else { [--no-scrape] }) | complete
    let reply = if $done.exit_code == $TIMEOUT_EXIT_CODE {
        {error: "timeout"}
    } else if $done.exit_code != 0 {
        {error: $"exit ($done.exit_code)"}
    } else {
        try { $done.stdout | from json | default {error: "bad json"} } catch { {error: "bad json"} }
    }

    assert (($reply | describe -d).type == record) $"agent-usage: ($script) printed no record"
    print ($reply | to json -r)
}
