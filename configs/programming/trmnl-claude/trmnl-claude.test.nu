#!/usr/bin/env -S nu --no-config-file
# The usage scan against a scratch ~/.claude: subagents and workflow agents count, each reply once, under its session.

use std/assert

const SCRIPT = path self scripts/trmnl-claude.nu
const TOKENS = 10

def reply [id: string]: nothing -> string {
    assert ($id | is-not-empty) "reply: without an id the scan falls back to the uuid"
    {
        type: assistant, timestamp: (date now | format date "%+"), requestId: $"req-($id)"
        message: {id: $id, model: claude-opus-5-6, usage: {input_tokens: $TOKENS, output_tokens: 0}}
    } | to json --raw
}

def main []: nothing -> nothing {
    let home = mktemp --directory --tmpdir dot-trmnl-test.XXXXXX
    let session = $home | path join .claude projects "-home-me-projects-demo" s1
    let workflow = $session | path join subagents workflows wf_1
    mkdir $workflow
    [(reply main) (reply main)] | str join "\n" | save $"($session).jsonl"
    reply agent | save ($session | path join subagents agent-a.jsonl)
    # a fork copies its parent's history
    [(reply main) (reply deep)] | str join "\n" | save ($workflow | path join agent-b.jsonl)

    let out = with-env {HOME: $home} {
        ^$nu.current-exe --no-config-file --commands $"use ($SCRIPT) usage-rows; usage-rows \(\(date now\) - 1day\) | to json --raw" | complete
    }
    rm --recursive --force $home
    assert equal $out.exit_code 0 $"trmnl-claude.test: the scan failed: ($out.stderr)"
    let rows = $out.stdout | from json
    assert equal ($rows.id | sort) ["agent req-agent" "deep req-deep" "main req-main"] "trmnl-claude.test: replies counted"
    assert equal ($rows.session | uniq) [s1] "trmnl-claude.test: an agent's usage belongs to the session that started it"
    assert equal ($rows.project | uniq) [demo] "trmnl-claude.test: project"
    assert equal ($rows.total | math sum) (3 * $TOKENS) "trmnl-claude.test: tokens"
}
