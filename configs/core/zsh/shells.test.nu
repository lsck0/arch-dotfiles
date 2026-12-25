#!/usr/bin/env -S nu --no-config-file
# The real rc files in an offline bwrap sandbox with fakes: every alias defined, every call reaching the right fake.

use checks.nu [check checks-exit sandbox-dirs env-args]
use std/assert

const HERE = path self .
const REPO = path self ../../..
const LIB = path self ../../../scripts/lib
const CONFIGS = path self ../..
const CLI_NU = path self ../../../scripts/lib/cli.nu
const NUSHELL_MOD = path self ../nushell
const SECRETS = path self ../../secrets
const ZSHRC = path self config/zshrc
const CONFIG_NU = path self ../nushell/config/config.nu
# a parse error drops nu -e into its prompt, which waits for input until this
const SESSION_WAIT_MAX = 10sec
const TEST_TIME_MAX = 5sec
const MARKERS_NU = "const AGENT_MARKERS"
const READY = "ready"
const REFUSED = "needs root"
const CALL_MARK = "@@"
const PERSON_TRASH = {zsh: "rm: trash -v", nu: "rm: true"}
const AGENT_TRASH = {zsh: "rm: none", nu: "rm: false"}
const ZOXIDE_ALIASES = [cd cdi]
const TELEMETRY_OFF = "DO_NOT_TRACK"
# a fake prints its name and args, plus the one variable its wrapper sets or clears
const FAKES = [
    [name show];
    [sudo null] [pacman null] [eza null] [bat null] [trash null] [magick null] [lazyjournal null] [lazydocker null]
    [gh-dash null] [kubecolor null] [lazygit null] [lazysql null] [lazyjj null] [git null]
    [claude DO_NOT_TRACK] [act DOCKER_HOST]
]
const TOGGLES = [toggle-route.nu toggle-anonymous-socks.nu]
const PACMAN_CASES = [
    [argv sudo];
    [[-Q] false]
    [[-Qi foo] false]
    [[--query --info foo] false]
    [[-T foo] false]
    [[--version] false]
    [[-h] false]
    [[-F ls] false]
    [[--files ls] false]
    [[-Fy] true]
    [[-Ss foo] false]
    [[-Si foo] false]
    [[--sync --search foo] false]
    [[-Sg] false]
    [[-Sl] false]
    [[-Sp foo] false]
    [[-S foo] true]
    [[--sync foo] true]
    [[-Sys foo] true]
    [[--sync --refresh --search foo] true]
    [[-Syu] true]
    [[-Sc] true]
    [[-Sw foo] true]
    [[-R foo] true]
    [[-U foo.pkg.tar.zst] true]
    [[-R -- -Q] true]
]
const PROXYCHAINS_OFF = "anonymous-socks-proxychains: run scripts/toggles/toggle-anonymous-socks.nu on first"
# shells null: both
const CALLS = [
    [call want shells];
    ["downgrade foo" "sudo downgrade foo" null]
    ["toron" "toggle-route.nu tor" null]
    ["toroff" "toggle-route.nu direct" null]
    ["e x" "eza x" null]
    ["l x" "eza -lh x" null]
    ["la x" "eza -lah x" null]
    ["ll x" "eza -lh x" null]
    ["ls x" "eza x" null]
    ["lt x" "eza -lah --tree x" null]
    ["ljournal x" "lazyjournal -T +00:00 x" null]
    ["git clone u" "git clone --recurse-submodules u" null]
    ["git status" "git status" null]
    ["convert a" "magick a" null]
    ["b x" "bat x" null]
    ["cat x" "bat x" null]
    ["ldocker" "lazydocker" null]
    ["lgithub" "gh-dash" null]
    ["kubectl get" "kubecolor get" null]
    ["lgit" "lazygit" null]
    ["lsql" "lazysql" null]
    ["ljj" "lazyjj" null]
    ["claude -p" "claude -p DO_NOT_TRACK=" null]
    ["printenv DO_NOT_TRACK" "1" null]
    ["act -l" "act -l DOCKER_HOST=unix://@RUNTIME@/podman/podman.sock" null]
    ["rm x" "trash -v x" [zsh]]
    ["trash-rm x" "trash -v x" [nu]]
    ["anonymous-socks-proxychains true" $PROXYCHAINS_OFF [zsh]]
]
const ZSH_ALIAS = '^alias (?<name>[\w-]+)='
const ZSH_FUNCTION = '^(?:function )?(?<name>[\w-]+)(?:\(\))? *\{'
const NU_ALIAS = '^alias (?<name>[\w-]+) ='
const NU_FUNCTION = '^def (?:--\w+ )*(?<name>[\w-]+) '
# an alias resolves its head where it is declared: one ahead of the def runs a missing external, its decl id null
const NU_UNRESOLVED = 'let custom = scope commands | where type == custom | get name
scope aliases | where aliased_decl_id == null and ($it.expansion | split row " " | first) in $custom
| get name | each { print $in } | ignore'
const SHELL_ALIASES_CALL = 'shell-aliases (?<name>[\w-]+)'

# The link verbs of zsh and nushell and each module's shell-aliases, written where they point.
const PREPARE_NU = '
use module.nu [shell-aliases]
def decls []: list<any> -> list<record> {
    reduce --fold [] {|d, acc|
        if ($d | describe | str starts-with "list") { $acc ++ ($d | decls) } else if $d == null { $acc } else {
            $acc | append $d
        }
    }
}
def materialize []: list<any> -> nothing {
    decls | each {|d|
        mkdir ($d.target | path dirname)
        match $d.kind {
            file => (if $d.content != null { $d.content | save --force $d.target } else { ^cp $d.source $d.target })
            link => (^ln -sfn $d.source $d.target)
            _ => (error make {msg: $"shells.test: no writer for a ($d.kind) declaration at ($d.target)"})
        }
    } | ignore
}
let input = open $env.DOT_TEST_INPUT
cd $input.zsh
use @ZSH@
zsh link $input.zsh_cfg | materialize
cd $input.nushell
use @NUSHELL@
nushell link $input.nushell_cfg | materialize
$input.dropins | each {|m| cd $m.dir; shell-aliases $m.name | materialize } | ignore
'

def line-starting [file: path, head: string]: nothing -> string {
    let found = open --raw $file | lines | where ($it | str starts-with $head)
    assert equal ($found | length) 1 $"($file) has ($found | length) lines starting with ($head)"
    $found | first
}

def cli-markers []: nothing -> list<string> {
    let markers = line-starting $CLI_NU $MARKERS_NU | parse --regex '\[(?<names>[^\]]*)\]' | get 0.names | split row " "
    assert ("CLAUDECODE" in $markers) "cli.nu names no marker of the agent most used here"
    assert ($markers | all { $in =~ '^[A-Z_]+$' }) $"no variable name in ($markers | str join ', ')"
    $markers
}

def quote []: string -> string {
    let text = $in
    let quoted = $"'($text | str replace --all "'" "'\\''")'"
    assert equal (^sh -c $"printf %s ($quoted)") ($text | str trim --right --char "\n") "sh reads a quoted argument as another"
    $quoted
}

def option-defaults [mod: path]: nothing -> record {
    let options = ^nu --no-config-file -I $LIB -c $"use ($mod | path join mod.nu | to nuon) [options]; $options | to nuon" | from nuon
    assert ($options | is-not-empty) $"($mod) declares no option"
    assert ($options | values | all { "default" in $in }) $"an option of ($mod) has no default, its link cannot render"
    $options | items {|k, o| {$k: $o.default} } | into record
}

# Every module outside the secrets submodule whose link drops shell-aliases, under the name it passes.
def dropin-modules []: nothing -> list<record> {
    let found = glob $"($CONFIGS)/**/mod.nu" --exclude [$"($SECRETS | path relative-to $CONFIGS)/**"]
        | each {|mod|
            {dir: ($mod | path dirname), name: (open --raw $mod | parse --regex $SHELL_ALIASES_CALL | get --optional 0.name)}
        }
        | where name != null
    assert ($found | is-not-empty) "no module drops shell-aliases, or its call is spelled another way"
    assert equal ($found.name | uniq --repeated) [] "two modules write one drop-in"
    # their aliases would be the owner's own, and a locked checkout has none
    assert not ($found.dir | any { str starts-with $SECRETS }) "a module of the secrets submodule is read"
    $found
}

def names [files: list<path>, regex: string]: nothing -> list<string> {
    assert ($regex | str contains "(?<name>") $"no name group in ($regex)"
    assert ($files | is-not-empty) "names read from no file"
    $files | where { path exists } | each { open --raw $in | parse --regex $regex | get name } | flatten | uniq | sort
}

def sandbox-create [root: path]: nothing -> record {
    let sandbox = sandbox-dirs $root | insert LANG C.UTF-8 | insert TZ UTC
    assert ($sandbox.HOME | str starts-with $root) $"the shells would start in ($sandbox.HOME)"
    $sandbox
}

# The command in the sandbox: the filesystem read-only but root, no network, its processes gone with it.
def bound [sandbox: record, root: path, command: list<string>]: nothing -> list<string> {
    assert ($command | is-not-empty) "an empty command would open an interactive shell"
    assert ($sandbox.HOME | path exists) $"bwrap cannot start in ($sandbox.HOME)"
    # a login's own variables would let a missing one pass
    assert ("DBUS_SESSION_BUS_ADDRESS" not-in $sandbox) "the sandbox reaches the live session bus"
    [env -i ...($sandbox | env-args) bwrap --ro-bind / / --dev-bind /dev /dev --proc /proc --bind $root $root
        --unshare-net --unshare-pid --die-with-parent --chdir $sandbox.HOME timeout --foreground $"($SESSION_WAIT_MAX / 1sec)" ...$command]
}

# --tty merges output and errors on a terminal, else stdin is /dev/null; --stdin-null and --stderr-file split them off.
def session [sandbox: record, root: path, command: list<string>, --tty, --stdin-null, --stderr-file: path]: nothing -> record {
    assert ($stderr_file == null or ($stderr_file | str starts-with $root)) $"($stderr_file) lies outside the sandbox"
    assert ($tty or not $stdin_null) "without a terminal stdin is null already"
    let inner = if $stderr_file != null { [sh -c 'exec "$@" 2>"$0"' $stderr_file ...$command] } else { $command }
    let inner = if $stdin_null { [sh -c 'exec "$@" </dev/null' sh ...$inner] } else { $inner }
    let argv = bound $sandbox $root $inner

    let r = if $tty {
        ^script -qec ($argv | each { quote } | str join " ") /dev/null | complete
    } else {
        ^sh -c 'exec "$@" </dev/null' sh ...$argv | complete
    }

    {exit: $r.exit_code, out: ($r.stdout | str replace --all "\r" "" | str trim), err: ($r.stderr | str trim)}
}

def shell-argv [shell: string, code: string]: nothing -> list<string> {
    assert ($shell in [zsh nu]) $"no session for ($shell)"
    assert ($code != "") $"($shell) would start and say nothing"
    if $shell == zsh { [zsh -i -c $code] } else { [nu -e $"($code)\nexit"] }
}

def prepare [root: path]: nothing -> record {
    let sandbox = sandbox-create $root
    let fakes = $root | path join fakes
    let dotfiles = $root | path join dotfiles

    mkdir $fakes ($dotfiles | path join scripts toggles)

    $FAKES | each {|f|
        let show = if $f.show != null { $" ($f.show)=${($f.show)-}" } else { "" }
        $"#!/bin/sh\necho \"($f.name) $*($show)\"\n" | save ($fakes | path join $f.name)
    }
    $TOGGLES | each {|t| $"#!/bin/sh\necho \"($t) $*\"\n" | save ($dotfiles | path join scripts toggles $t) }

    ^chmod +x ...(glob $"($fakes)/*") ...(glob $"($dotfiles)/scripts/toggles/*")
    let input = $root | path join prepare.nuon
    let runnable = ls --long $fakes | where mode starts-with "rwx" | length
    assert equal $runnable ($FAKES | length) "a fake that cannot run lets the real program answer"
    assert equal ($FAKES.name | uniq --repeated) [] "two fakes of one program"

    {
        zsh: $HERE, nushell: $NUSHELL_MOD
        zsh_cfg: (option-defaults $HERE | insert deps {core/fastfetch: {on_shell_start: false}})
        nushell_cfg: (option-defaults $NUSHELL_MOD | insert deps {core/fastfetch: {on_shell_start: false}})
        dropins: (dropin-modules)
    } | to nuon | save $input

    let prepare_nu = $PREPARE_NU | str replace "@ZSH@" ($HERE | to nuon) | str replace "@NUSHELL@" ($NUSHELL_MOD | to nuon)
    let host = $sandbox | insert PATH ($env.PATH | str join ":") | insert DOTFILES $REPO | insert DOT_TEST_INPUT $input
    let run = (^env -i ...($host | env-args) bwrap --ro-bind / / --dev /dev --proc /proc --bind $root $root --unshare-net
        --die-with-parent nu --no-config-file -I $LIB -c $prepare_nu) | complete

    {
        sandbox: ($sandbox | insert PATH $"($fakes):/usr/bin" | insert DOTFILES $dotfiles)
        row: (check "prepare: link verbs render" {exit: 0, stderr: ""} {exit: $run.exit_code, stderr: ($run.stderr | str trim)})
    }
}

def start-clean [sandbox: record, root: path, shell: string]: nothing -> list<record> {
    let code = if $shell == zsh { $"print -r -- ($READY)" } else { $"print ($READY)" }
    let tty = session $sandbox $root (shell-argv $shell $code) --tty
    let plain = session $sandbox $root (shell-argv $shell $code)
    assert ($sandbox.PATH | str starts-with ($root | path join fakes)) "the real programs come before the fakes"

    [
        (check $"($shell): starts clean at a terminal" {exit: 0, out: $READY} ($tty | select exit out))
        (check $"($shell): starts clean without a terminal" {exit: 0, out: $READY, err: ""} $plain)
    ]
}

# sudo-at-terminal and the rm alias or trash setting, for a person or each agent marker, with or without a terminal.
def guard [sandbox: record, root: path, shell: string]: nothing -> list<record> {
    let code = if $shell == zsh {
        'print -r -- "rm: ${aliases[rm]-none}"; sudo-at-terminal true'
    } else {
        'print $"rm: ($env.config.rm.always_trash)"; try { sudo-at-terminal true } catch {|e| print --stderr $e.msg }'
    }

    let agents = cli-markers | each {|m| {name: $"agent ($m) at a terminal", markers: [$m], tty: true, stdin: true, stderr: false, ran: false} }

    let cases = [
        {name: "no terminal", markers: [], tty: false, stdin: false, stderr: false, ran: false}
        {name: "input off the terminal", markers: [], tty: true, stdin: false, stderr: false, ran: false}
        {name: "errors off the terminal", markers: [], tty: true, stdin: true, stderr: true, ran: false}
        {name: "person at a terminal", markers: [], tty: true, stdin: true, stderr: false, ran: true}
        ...$agents
    ]

    assert equal ($cases.name | uniq --repeated) [] "two cases share a name, and their error file"
    assert equal ($cases | where ran | length) 1 "root is for one case only, a person at a terminal"
    # else stderr could never be told from stdout
    assert ($cases | where stderr | all { $in.tty }) "errors off a terminal that was never there"
    $cases | par-each {|c|
        let env_case = $c.markers | reduce --fold $sandbox {|m, acc| $acc | insert $m 1 }
        let err_file = if $c.stderr { $root | path join $"err-($shell)-($c.name | str replace --all ' ' '-')" }
        let r = session $env_case $root (shell-argv $shell $code) --tty=$c.tty --stdin-null=($c.tty and not $c.stdin) --stderr-file=$err_file
        let err = if $err_file != null and ($err_file | path exists) { open --raw $err_file } else { $r.err }
        let out = $r.out | lines
        let ran = "sudo true" in $out
        let refused = ($r.out + $err) | str contains $REFUSED
        let trash = $out | where ($it | str starts-with "rm: ") | get --optional 0
        let want_trash = if ($c.markers | is-empty) { $PERSON_TRASH | get $shell } else { $AGENT_TRASH | get $shell }

        check $"($shell), ($c.name)" {ran: $c.ran, refused: (not $c.ran), trash: $want_trash} {ran: $ran, refused: $refused, trash: $trash}
    }
}

def calls-for [shell: string, runtime: path]: nothing -> list<record> {
    assert ("sudo" in $FAKES.name) "the calls would ask for real root"
    assert ($PACMAN_CASES | any { $in.sudo }) "no pacman case needs root"
    assert ($PACMAN_CASES | any { not $in.sudo }) "no pacman case runs without root"
    let pacman = $PACMAN_CASES | each {|c|
        let args = $c.argv | str join " "
        {call: $"pacman ($args)", want: (if $c.sudo { $"sudo pacman ($args)" } else { $"pacman ($args)" })}
    }
    let calls = $CALLS | where { $in.shells == null or $shell in $in.shells } | each {|c|
        {call: $c.call, want: ($c.want | str replace "@RUNTIME@" $runtime)}
    }
    let all = $pacman ++ $calls
    assert not ($all | any { $in.want | str contains "@" }) "a placeholder is left in what a call should print"
    assert equal ($all.call | uniq --repeated) [] $"a call is listed twice for ($shell)"
    $all
}

# One person's session: the names it defines, the agent markers it names, then every call.
def calls [sandbox: record, root: path, shell: string]: nothing -> list<record> {
    # zsh exports it from environment.d through zshenv; nu reads none, so its session gets it as a login would
    let sandbox = if $shell == nu { $sandbox | insert $TELEMETRY_OFF 1 } else { $sandbox }
    let list = calls-for $shell $sandbox.XDG_RUNTIME_DIR

    let head = if $shell == zsh {
        [$"print -r -- '($CALL_MARK) aliases'" 'print -rl -- ${(k)aliases}' $"print -r -- '($CALL_MARK) functions'"
            'print -rl -- ${(k)functions}' $"print -r -- '($CALL_MARK) markers'" 'functions agent-session']
    } else {
        [$"print '($CALL_MARK) aliases'" 'scope aliases | get name | each { print $in } | ignore'
            $"print '($CALL_MARK) functions'" 'scope commands | where type == custom | get name | each { print $in } | ignore'
            $"print '($CALL_MARK) markers'" 'print ($AGENT_MARKERS | str join " ")'
            $"print '($CALL_MARK) unresolved'" $NU_UNRESOLVED]
    }

    let body = $list | enumerate | each {|c|
        if $shell == zsh {
            $"print -r -- '($CALL_MARK) ($c.index)'\n($c.item.call)"
        } else {
            $"print '($CALL_MARK) ($c.index)'\ntry { ($c.item.call) | print } catch {|e| print $e.msg }"
        }
    }
    # zsh exits with its last call's status, the proxychains refusal's 1
    let tail = if $shell == zsh { [true] } else { [] }

    let r = session $sandbox $root (shell-argv $shell ($head ++ $body ++ $tail | str join "\n")) --tty

    let blocks = $r.out | lines | str trim | reduce --fold {current: null, blocks: {}} {|line, acc|
        if ($line | str starts-with $"($CALL_MARK) ") {
            let key = $line | str substring ($CALL_MARK | str length | $in + 1)..
            {current: $key, blocks: ($acc.blocks | insert $key [])}
        } else if $acc.current != null {
            $acc | update blocks { update $acc.current { append $line } }
        } else { $acc }
    } | get blocks
    let rc = if $shell == zsh { [$ZSHRC] } else { [$CONFIG_NU] }
    assert (which bwrap | is-not-empty) "no bwrap, the shells would run in this login's own home"
    assert ($rc | all { path exists }) $"no ($rc | str join ', ')"

    let dropins = dropin-modules | each {|m| $m.dir | path join config $"aliases.($shell)" }
    let alias_regex = if $shell == zsh { $ZSH_ALIAS } else { $NU_ALIAS }
    let function_regex = if $shell == zsh { $ZSH_FUNCTION } else { $NU_FUNCTION }
    let zoxide = if (which zoxide | is-not-empty) { $ZOXIDE_ALIASES } else { [] }
    let aliases = $blocks.aliases? | default []
    let functions = $blocks.functions? | default []

    let markers = if $shell == zsh {
        $blocks.markers? | default [] | str join "\n" | parse --regex '\$\{(?<name>\w+)-\}' | get name
    } else {
        $blocks.markers? | default [] | str join " " | split row " " | where { is-not-empty }
    }

    [
        (check $"($shell): calls session exits" 0 $r.exit)
        (check $"($shell): every rc and drop-in alias defined" []
            (names ($rc ++ $dropins) $alias_regex | append $zoxide | where $it not-in $aliases))
        (check $"($shell): every rc and drop-in function defined" []
            (names ($rc ++ $dropins) $function_regex | where $it not-in $functions))
        (check $"($shell): names cli.nu's agent markers" (cli-markers) $markers)
    ] ++ (if $shell == nu {
        [(check "nu: no alias declared ahead of the def it names" [] ($blocks.unresolved? | default []))]
    } else { [] }) ++ ($list | enumerate | each {|c|
        check $"($shell): ($c.item.call)" [$c.item.want] ($blocks | get --optional ($c.index | into string) | default [])
    })
}

def main [] {
    if (which zsh nu bwrap script | length) < 4 { print --stderr "shells.test: warn: skipped, needs zsh, nu, bwrap and script"; return }

    if (do { ^bwrap --ro-bind / / --unshare-net --unshare-pid true } | complete).exit_code != 0 {
        print --stderr "shells.test: warn: skipped, no user namespaces"
        return
    }

    let root = mktemp --directory --tmpdir dot-shells-test-XXXXXX
    assert not ($root | str starts-with $REPO) "the sandbox would be written into the checkout"
    let start = date now

    let rows = try {
        let prepared = prepare $root
        if not $prepared.row.ok {
            [$prepared.row]
        } else {
            let sandbox = $prepared.sandbox
            # the first starts fill the completion, init and history caches the parallel sessions then only read
            let starts = [zsh nu] | each {|s| start-clean $sandbox $root $s } | flatten
            let rest = [zsh nu] | each {|s| [{|| guard $sandbox $root $s } {|| calls $sandbox $root $s }] } | flatten
            | par-each {|run| do $run } | flatten

            [$prepared.row] ++ $starts ++ $rest
        }
    } catch {|e|
        rm --recursive --force $root
        error make {msg: $"shells.test: ($e.rendered)"}
    }

    let took = (date now) - $start
    assert ($rows | is-not-empty) "nothing was checked"

    rm --recursive --force $root
    checks-exit shells.test $rows --took $took --budget $TEST_TIME_MAX
}
