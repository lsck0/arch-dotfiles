#!/usr/bin/env -S nu --no-config-file
# Root on session-chosen argv: each --flag=(expr) is refused unevaluated, and the polkit verb lists take nothing else.

use std/assert
use scripts/toggle-root.nu [anonsocks-rate-cap-loaded firewall-start]
use ../../../scripts/launchers.test.nu [hostile]

const HERE = path self .
const HELPER = $HERE | path join scripts toggle-root.nu
const RULES = $HERE | path join config 49-toggles.rules
const PERSONA_CGROUP = "user.slice/user-1000.slice/user@1000.service/app.slice/anonymous-socks-tor.service"

# Every argv ends in usage or a parse error, so none reaches a verb's commands.
def injections [marker: path]: nothing -> list<list<string>> {
    let forms = hostile $marker | where { $in | str contains $marker }
    assert ($forms | is-not-empty) "no hostile argument would leave the marker"
    $forms | each {|form|
        [[$form] [tlp $form] [$form tlp balanced] [anonsocks persona-on "64" $form] [guard-stop $form] [trust $form]]
    } | flatten
}

def helper-refuses []: nothing -> nothing {
    let work = mktemp --directory
    let marker = $work | path join evaluated

    let usage = ^$HELPER nope | complete
    assert ($usage.stderr | str contains "usage: toggle-root") "the helper does not start, so it refuses anything"
    let unrefused = injections $marker | where {|argv|
        let run = ^$HELPER ...$argv | complete
        let evaluated = $marker | path exists
        rm --force $marker
        $evaluated or $run.exit_code == 0
    }
    rm --recursive $work

    assert equal $unrefused [] "argv evaluated or accepted"
    let main_plain = (open --raw $HELPER) =~ '(?m)^def main \[\.\.\.args: string\] \{$'
    assert $main_plain "main must stay `def main [...args: string]`: --wrapped or a flag makes nu evaluate arguments as root"
}

# A verb list of the rules file as one anchored pattern, built the way the rule builds it.
def rule-verbs [name: string]: nothing -> string {
    let list = '(?s)var ' + $name + ' = new RegExp\("\^\(" \+ \[(?<list>.*?)\]\.join'
    let block = open --raw $RULES | parse --regex $list | get 0.list
    let verbs = $block | parse --regex '"(?<verb>[^"\n]+)"' | get verb | str replace --all '\\' '\'
    assert ($verbs | is-not-empty) $"($name) lists no verb, its pattern would allow the empty one"
    assert not ($verbs | any { $in =~ '\.\*|\.\+' }) $"($name) holds a pattern for any argument"
    $"^\(($verbs | str join '|')\)$"
}

def rule-allowlist []: nothing -> nothing {
    let unprompted = rule-verbs VERBS_UNPROMPTED
    let lowering = rule-verbs VERBS_LOWERING
    assert ($unprompted != $lowering) "one list was read twice"

    let cases = [
        [verb unprompted lowering];
        ["tlp balanced" true false] ["tlp start" true false] ["tlp fullcharge" true false] ["tlp setcharge" true false]
        ["wg down" true false] ["vllm on" true false] ["ollama off" true false]
        ["firewall restrictive" true false] ["firewall raise-default" true false] ["portal off" true false]
        ["trust off" true false] ["trust on" false true] ["trust" false false] ["trust on " false false]
        ["trust on --x=(id)" false false] ["trust forever" false false]
        ["portmaster-restore" true false] ["tor-start" true false]
        ["anonsocks nft-off" true false] ["anonsocks rate-on 9061 10 5" true false]
        [$"anonsocks persona-on 128 ($PERSONA_CGROUP)" true false]
        ["firewall default" false true] ["firewall permissive" false true] ["portal on" false true]
        ["guard-stop portmaster.service" false true] ["guard-stop tor-router.service portmaster.service" false true]
        ["" false false] ["tlp" false false] ["tlp balanced " false false] ["tlp --x=(id)" false false]
        ["tlp balanced --x=(id)" false false] ["--x=(id) tlp balanced" false false] ["firewall" false false]
        ["guard-stop" false false] ["guard-stop fw-lockdown.service" false false] ["wg up\n" false false] ["tor-start tor-router.service" false false]
        ["anonsocks rate-on 1 1 1 --x=(id)" false false] ["anonsocks persona-on 64 user.slice/(id)" false false]
        ["anonsocks persona-on 64 /etc" false false] ["portal on --x=$(id)" false false]
    ]

    for c in $cases {
        let got = {unprompted: ($c.verb =~ $unprompted), lowering: ($c.verb =~ $lowering)}
        assert equal $got ($c | reject verb) $"rule on '($c.verb)'"
    }

    let refuses_rest = (open --raw $RULES | str trim) =~ '(?s)return polkit\.Result\.NO;\n\}\);$'
    assert $refuses_rest "the helper's rule must end by refusing every other command line"
}

# nft's own listing of the rule the helper loads, for a pool and for one port.
def rate-cap-listing [dport: string, rate: int, extra: string = ""]: nothing -> string {
    assert ($rate > 0) "nft lists no cap of zero"
    assert ($dport =~ '^\d+(-\d+)?$') $"nft lists no port ($dport)"
    $"table inet anonymous_socks {
\tchain out {
\t\ttype filter hook output priority filter; policy accept;
\t\toif \"lo\" tcp dport ($dport) ct state new limit rate over ($rate)/second burst 5 packets drop
($extra)\t}
}
"
}

def rate-cap-compare []: nothing -> nothing {
    let pool = rate-cap-listing "9061-9070" 5

    let cases = [
        [listing port last rate want];
        [$pool 9061 9070 5 true] [(rate-cap-listing "9061" 5) 9061 9061 5 true]
        [$pool 9061 9070 50 false] [$pool 9061 9071 5 false] [$pool 9060 9070 5 false] [$pool 9061 9061 5 false]
        [(rate-cap-listing "9061-9070" 5 "\t\taccept\n") 9061 9070 5 false]
        [(rate-cap-listing "1-65535" 5) 9061 9070 5 false] ["" 9061 9070 5 false]
    ]

    for c in $cases {
        let got = anonsocks-rate-cap-loaded $c.listing $c.port $c.last $c.rate
        assert equal $got $c.want $"rate cap ($c.port)-($c.last) at ($c.rate) against ($c.listing | to nuon)"
    }
}

# llm/ollama and llm/vllm declare their sockets enabled: a toggle that enables or disables them fights the next apply.
def llm-toggles-runtime-only []: nothing -> nothing {
    let helper = open --raw $HELPER
    let branch = $helper | parse --regex '(?s)\[2, \$server\] if \$server in \$MODEL_SERVERS => \{(?<body>.*?)\n        \}' | get 0?.body
    let table = $helper | parse --regex '(?s)\nconst MODEL_SERVERS = \{(?<rows>.*?)\n\}' | get 0?.rows
    assert ($table != null) "no MODEL_SERVERS table"
    assert ($branch != null) "no model server branch"
    assert ($branch !~ 'systemctl (enable|disable)') "a model server must start and stop its socket, never enable or disable it"

    for unit in [vllm ollama] {
        assert ($helper =~ $"\(?m\)^\\s+($unit): \\[($unit).socket ") $"no ($unit) row in MODEL_SERVERS, its socket first"
    }
}

# A ruleset that does not load never leaves the machine without one, and the caller hears of it.
def firewall-fallback []: nothing -> nothing {
    let dir = mktemp --directory --tmpdir dot-toggle-root-test-XXXXXX
    let log = $dir | path join calls
    '#!/bin/sh
case "$1" in
    is-active) [ "$3" = "$ACTIVE" ] ;;
    start) echo "$2" >> "$CALLS"; [ "$2" != "$BROKEN" ] ;;
esac
' | save ($dir | path join systemctl)
    ^chmod +x ($dir | path join systemctl)
    let inbound = "fw-inbound.service"
    let lockdown = "fw-lockdown.service"

    for c in [
        [state active broken starts fails];
        [default $lockdown "" [$inbound] false]
        [default $lockdown $inbound [$inbound $lockdown] true]
        [default "" $inbound [$inbound $lockdown] true]
        [restrictive $inbound $lockdown [$lockdown $inbound] true]
        [restrictive "" $lockdown [$lockdown] true]
    ] {
        "" | save --force $log
        let env_stub = {PATH: ($env.PATH | prepend $dir), CALLS: $log, ACTIVE: $c.active, BROKEN: $c.broken}
        let failure = with-env $env_stub { firewall-start $c.state }
        assert equal (open --raw $log | lines) $c.starts $"firewall ($c.state) from '($c.active)', '($c.broken)' broken"
        assert equal ($failure != null) $c.fails $"firewall ($c.state), '($c.broken)' broken: ($failure)"
    }

    rm --recursive --force $dir
}

def main [] {
    firewall-fallback
    helper-refuses
    rule-allowlist
    rate-cap-compare
    llm-toggles-runtime-only
}
