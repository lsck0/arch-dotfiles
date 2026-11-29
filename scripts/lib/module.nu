# The module API: each declaration returns a record a mod.nu verb emits; converge.nu applies the difference.

export use log.nu [log-info log-note log-warn log-err log-debug]
export use profile.nu [profile-has profile-load profile-owner]
export use platform.nu [platform-has display-xwayland-scale gpu-list monitors-live monitors-main monitors-xwayland-scale]
export use json.nu [json-set json-delete]
export use secrets.nu [secret-is-plaintext secret-path secret-seed-guard secret-seed-mark SECRET_SEED_MARKER owner-unlocked system-secret]
use fetch.nu [fetch-file-done fetch-file-cached fetch-git-done]
use state.nu [nu-bin LIB_DIR HOOK_WATCH_PREFIX HOOK_RUN_PREFIX]
# what a module may read of the engine's state: its records, the root's state paths, the install chain's secrets
# banner, a step's pending exit code, a running process or unit, an existing group; and the text and file primitives
export use state.nu [xdg env-file-load file-trim file-lines text-render sqlite-snapshot process-running unit-active group-exists recorded-hashes SYSTEM_STATE SYSTEM_REPO EXIT_PENDING SECRETS_ISSUE]
export use ../../configs/core/wallust/scripts/palette.nu [palette-load]

export const DECL_KEYS = [kind target source content mode generated inplace edits state now argv creates key done undo requires then network timeout]
export const DECL_KINDS = [file link json ini unit exec step unreadable]
const MODE_FILE = "644"
const BIN_DIR = ".local/bin"
const DESKTOP_SYSTEM_DIR = "/usr/share/applications"
const DESKTOP_ENTRY = "[Desktop Entry]"
# each agent harness skills-link and mcp-servers serve, by its command, with its home dir
const AGENT_HOMES = {claude: ".claude", copilot: ".copilot", gemini: ".gemini", hermes: ".hermes"}
# an app rewriting a watched path in bursts would retrigger its hook in a loop
const HOOK_BRAKE = "StartLimitIntervalSec=1min\nStartLimitBurst=20\n"
# a burst settles before the hook reads: changes during the wait join the running start, and the hook then sees the
# last write. Audacity's exit save was about 20 changes in 7 s, which ran into the brake and failed the hook.
const HOOK_SETTLE = "ExecStartPre=/usr/bin/sleep 2\n"
const MCP_GATE = path self ../mcp-gate.py
const MCP_LOCK_KEY_LENGTH = 16

def decl [kind: string, target: string, fields: record]: nothing -> record {
    {
        kind: $kind target: $target source: null content: null mode: $MODE_FILE generated: false inplace: false edits: []
        state: null now: false argv: [] creates: null key: null done: false undo: [] requires: null then: [] network: false timeout: null
    } | merge $fields
}

# The X11 scale of the compositor this module reads (meta.reads): its xwayland_scale option, else what its monitors
# imply (as its platform.lua derives it), else the form factor's.
export def xwayland-scale-for [cfg: record]: nothing -> int {
    let form_factor = $env.FORM_FACTOR? | default ""
    let compositor = $cfg.deps? | default {} | values | where {|d| "xwayland_scale" in ($d | columns) } | get --optional 0
    if $compositor == null { return (display-xwayland-scale $form_factor) }
    let monitors = $compositor.monitors? | default []
    let main = $compositor.main_monitor? | default (monitors-main $monitors)
    $compositor.xwayland_scale | default (monitors-xwayland-scale $monitors $main $form_factor)
}

def module-path [file: path]: nothing -> path {
    $file | path expand --no-symlink
}

def layer-is-system []: nothing -> bool {
    ($env.DOT_LAYER? | default user) == "system"
}

# systemctl's scope flag for the running layer.
def layer-scope []: nothing -> string {
    if (layer-is-system) { "--system" } else { "--user" }
}

# key set to value, left out while value is empty.
def set-nonempty [key: string, value: any]: record -> record {
    if ($value | is-empty) { $in } else { $in | upsert $key $value }
}

# The systemd unit dir of the running layer: /etc/systemd/system for the system layer, else the user's.
export def unit-dir []: nothing -> path {
    if (layer-is-system) { "/etc/systemd/system" } else { xdg config systemd user }
}

# Copies src to dest as a managed file; --then runs once dest changed (a restart, a reload); --in-place as file-text.
export def file-copy [src: path, dest: path, --mode: string = $MODE_FILE, --in-place, --then: list<string> = []]: nothing -> record {
    decl file $dest {source: (module-path $src), mode: $mode, inplace: $in_place, then: $then}
}

# A system verb's whole declaration while what decides it lies in path, which only root reads (a root-only password,
# a dir of the package's own group): an unprivileged plan shows the module checked at apply and keeps what it recorded,
# instead of planning its removal. Root reads every path, so as root it is the plan's error.
export def root-decides [path: path]: nothing -> record {
    decl unreadable $path {}
}

# --generated is overwritten without a drift check whenever its module runs; --in-place keeps the inode for watchers.
export def file-text [dest: path, content: string, --mode: string = $MODE_FILE, --generated, --in-place, --then: list<string> = []]: nothing -> record {
    decl file $dest {content: $content, mode: $mode, generated: $generated, inplace: $in_place, then: $then}
}

# Writes src to dest with each @key@ replaced by its value (text-render).
export def file-render [src: path, dest: path, values: record, --mode: string = $MODE_FILE, --generated, --then: list<string> = []]: nothing -> record {
    decl file $dest {content: (open --raw $src | text-render $values), mode: $mode, generated: $generated, then: $then}
}

# Copies each src into dir under its own name.
export def files-into [dir: path, ...srcs: path]: nothing -> list<record> {
    $srcs | each {|src| file-copy $src ($dir | path join ($src | path basename)) }
}

# The --then reloading udev's rules and triggering the devices matching trigger (none: the reload alone), then and.
export def --wrapped udev-reload [...trigger: string, --and: string]: nothing -> list<string> {
    if ($trigger | is-empty) and $and == null { return [udevadm control --reload] }
    let triggered = if ($trigger | is-not-empty) { $"udevadm trigger ($trigger | str join ' ')" }
    [sh -c (["udevadm control --reload" $triggered $and] | compact | str join " && ")]
}

# Installs src into /etc/udev/rules.d under its own name, reloading and triggering through udev-reload; --then
# replaces that reload, for one shared with another declaration.
export def --wrapped udev-rules [src: path, ...trigger: string, --then: list<string>]: nothing -> record {
    file-copy $src $"/etc/udev/rules.d/($src | path basename)" --then ($then | default (udev-reload ...$trigger))
}

# Installs src into /etc/polkit-1/rules.d as name (default its own), rendered with values when given (file-render).
export def polkit-rules [src: path, --name: string, --values: record]: nothing -> record {
    let dest = $"/etc/polkit-1/rules.d/($name | default ($src | path basename))"
    if $values == null { file-copy $src $dest } else { file-render $src $dest $values }
}

# Symlinks dest to src in the repo, for an app that must read the repo live.
export def file-link [src: path, dest: path]: nothing -> record {
    decl link $dest {source: (module-path $src)}
}

# The l-* skill dirs under root.
export def skill-dirs [root: path]: nothing -> list<path> {
    glob ($root | path expand | path join "l-*") --no-file --no-symlink | sort
}

# The agent harnesses on PATH, by command; part of every module's input hash, so one installed later is served too.
export def agents-installed []: nothing -> list<string> {
    $AGENT_HOMES | columns | where {|agent| which $agent | is-not-empty }
}

# Links each skill dir under root into the skills dir of every installed agent harness.
export def skills-link [root: path]: nothing -> list<record> {
    let dirs = skill-dirs $root
    agents-installed | each {|agent|
        let home = $AGENT_HOMES | get $agent
        $dirs | each {|d| file-link $d ($nu.home-dir | path join $home skills ($d | path basename)) }
    } | flatten
}

# A step's body: replaces the live dir by a link to its synced copy in ~/sync while the live one is absent or empty
# (--same: or identical to the copy). One holding other data stays with a note for a hand merge: dot never fills
# ~/sync. who names the module in the note.
export def sync-link [live: path, synced: path, who: string, --same]: nothing -> nothing {
    if ($live | path type) == symlink or not ($synced | path exists) { return }
    let empty = not ($live | path exists) or (ls $live | is-empty)
    if not $empty and not ($same and (^diff -rq $live $synced | complete).exit_code == 0) {
        print $"note: ($who): ($live) holds data: merge it into ($synced) by hand, then dot apply links it"
        return
    }
    rm --recursive --force $live   # absent, empty or identical to the synced copy, checked above
    mkdir ($live | path dirname)
    ^ln -s $synced $live
}

# Links each script into ~/.local/bin under its stem.
export def link-commands [...files: path]: nothing -> list<record> {
    $files | each {|file| file-link $file ($nu.home-dir | path join $BIN_DIR ($file | path parse | get stem)) }
}

# The module's aliases and defs for its tools, config/aliases.nu and config/aliases.zsh as far as it has them, dropped
# in as <name>.nu into nushell's user autoload dir and <name>.zsh into the conf.d core/zsh's zshrc sources.
export def shell-aliases [name: string]: nothing -> list<record> {
    [[src dir]; [config/aliases.nu (xdg config nushell autoload)] [config/aliases.zsh (xdg config zsh conf.d)]]
    | where { $in.src | path exists }
    | each {|f| file-copy $f.src ($f.dir | path join $"($name).($f.src | path parse | get extension)") }
}

# Applies json-set/json-delete edits to a live JSON file, keeping every other key; a record sets its top-level keys.
export def json-merge [file: path, edits: oneof<list<record>, record>, --then: list<string> = []]: nothing -> record {
    let edits = if ($edits | describe) =~ '^record' { $edits | items {|key, value| json-set [$key] $value } } else { $edits }
    decl json $file {edits: $edits, then: $then}
}

# An installed package's upstream version, epoch and pkgrel stripped (`1:3.7.9-1` is `3.7.9`); null when not installed.
export def package-version [name: string]: nothing -> oneof<string, nothing> {
    let installed = ^pacman -Q $name | complete
    if $installed.exit_code != 0 { return null }
    $installed.stdout | str trim | split row " " | last | str replace --regex '^\d+:' '' | str replace --regex '-[^-]+$' ''
}

# Sets whole keys in a desktop entry's [Desktop Entry] group, for desktop-override's edit: a key the group has is
# replaced in place, one it lacks goes right under the header, never into a [Desktop Action] group.
export def desktop-set [values: record]: string -> string {
    let lines = $in | lines
    let start = ($lines | enumerate | where item == $DESKTOP_ENTRY | first).index + 1
    let group = $lines | skip $start | take while { $in !~ '^\[' }
    let set = $values | items {|key, value| {prefix: $"($key)=", line: $"($key)=($value)"} }
    let edited = $group | each {|line| $set | where {|s| $line | str starts-with $s.prefix } | get --optional 0.line | default $line }
    let added = $set | where {|s| not ($group | any { str starts-with $s.prefix }) } | get line
    $lines | take $start | append $added | append $edited | append ($lines | skip ($start + ($group | length)))
    | to text
}

# A spec with a `gate: {probe: "host:port", app}` runs through scripts/mcp-gate.py: the server while the app listens,
# else a server with no tools that says to start it, so an agent session never shows it failed.
def mcp-gated [name: string]: any -> any {
    let spec = $in
    if $spec == null or $spec.gate? == null { return $spec }
    let head = [$MCP_GATE --probe $spec.gate.probe --app $spec.gate.app --name $name]
    let args = if $spec.type? == http { $head ++ [--url $spec.url] } else { $head ++ [-- $spec.command] ++ ($spec.args? | default []) }
    # headers through the environment, which only the owner reads, not argv, which every local user does
    let headers = $spec.headers? | default {}
    let environment = $spec.env? | default {} | set-nonempty MCP_GATE_HEADERS (if ($headers | is-not-empty) { $headers | to json -r })
    {type: stdio, command: python3, args: $args} | set-nonempty env $environment
}

# A Claude Code server spec in another agent's form; null where that agent has no counterpart.
def mcp-form [agent: string]: any -> any {
    let spec = $in
    if $spec == null or $agent == claude { return $spec }
    # a headersHelper is a command Claude Code runs for its headers
    if $spec.headersHelper? != null { return null }
    let stdio = $spec.type? in [null stdio]
    match $agent {
        gemini => (if $stdio { $spec | reject --optional type } else { $spec })
        copilot => ($spec | upsert type (if $stdio { "local" } else { $spec.type }) | upsert tools ["*"])
        hermes => ($spec | reject --optional type)
    }
}

# Registers MCP servers with every installed coding agent, name -> spec in Claude Code's form ({type: stdio, command,
# args, env} or {type: http, url, headers}), optionally with a `gate` (mcp-gated); null drops the name. Claude Code
# reads ~/.claude.json, Gemini ~/.gemini/settings.json and Copilot ~/.copilot/mcp-config.json, each in its own form.
# Hermes rewrites its YAML config itself, so its form goes to ~/.hermes/mcp-servers.json, a dropped name kept as null,
# and programming/hermes sets that into each profile. A server with a headersHelper reaches Claude Code only.
export def mcp-servers [servers: record]: nothing -> list<record> {
    let home = $nu.home-dir
    [
        [agent file key];
        [claude ($home | path join .claude.json) [mcpServers]]
        [gemini ($home | path join .gemini settings.json) [mcpServers]]
        [copilot ($home | path join .copilot mcp-config.json) [mcpServers]]
        [hermes ($home | path join .hermes mcp-servers.json) []]
    ] | where agent in (agents-installed) | each {|t|
        let edits = $servers | items {|name, spec|
            let form = $spec | mcp-gated $name | mcp-form $t.agent
            if $form != null or $t.agent == hermes { json-set ($t.key | append $name) $form } else { json-delete ($t.key | append $name) }
        }
        # the specs may carry a token, and only Claude Code keeps its own file private
        json-merge $t.file $edits --then (if $t.agent == claude { [] } else { [chmod "600" $t.file] })
    }
}

def mcp-stdio [command: path, args: list<string>, env_vars: record, gate: record]: nothing -> record {
    {type: stdio, command: $command, args: $args} | set-nonempty env $env_vars | set-nonempty gate $gate
}

# A script of the module as the MCP server name: linked into ~/.local/bin (link-commands) and registered from there.
export def mcp-command [name: string, script: path, --env-vars: record = {}, --gate: record = {}]: nothing -> list<record> {
    let command = $nu.home-dir | path join $BIN_DIR ($script | path parse | get stem)
    (link-commands $script) ++ (mcp-servers {$name: (mcp-stdio $command [] $env_vars $gate)})
}

# An npm MCP server's dependencies: dir's package.json and lock copied into prefix and installed there by `npm ci`
# (the exec <name>-install), again whenever the lock changes.
export def mcp-npm [name: string, dir: path, prefix: path, --ignore-scripts]: nothing -> list<record> {
    let lock = $dir | path join package-lock.json
    let node_modules = $prefix | path join node_modules
    let flags = if $ignore_scripts { [--ignore-scripts] } else { [] }
    [
        (file-copy ($dir | path join package.json) ($prefix | path join package.json))
        (file-copy $lock ($prefix | path join package-lock.json))
        (exec $"($name)-install" [npm ci ...$flags --no-audit --no-fund --prefix $prefix] --creates $node_modules
            --key (open --raw $lock | hash sha256 | str substring 0..<$MCP_LOCK_KEY_LENGTH) --undo [rm -rf $node_modules] --network)
    ]
}

# $0 the venv, $1 the cutoff date, $2 the package, $3 the module, $4 the entry point, the rest uv venv's flags
const MCP_VENV_BUILD = 'venv=$0 cutoff=$1 pkg=$2 module=$3 entry=$4 && shift 4 && rm -rf "$venv.new" && uv venv --quiet --relocatable "$@" "$venv.new" && uv pip install --quiet --python "$venv.new/bin/python" --exclude-newer "$cutoff" "$pkg" && "$venv.new/bin/python" -c "import $module" && test -x "$venv.new/bin/$entry" && rm -rf "$venv" && mv "$venv.new" "$venv"'

# A PyPI MCP server: <pkg> (name==version) in a venv of its own under the data dir, its dependencies frozen at the
# <frozen> date, built at apply time (the build ends importing <module>) and registered as the venv's <argv.0> entry
# point, so an agent session starts the server itself, with no uv parent kept beside it. Built again once the venv's
# python is gone: bin/python links to an interpreter a python upgrade removes. The build is a relocatable venv beside
# the live one that replaces it only when whole, so a failed build leaves the registered command as it was. Nothing
# without uv.
export def mcp-uvx [
    name: string, pkg: string, frozen: string, argv: list<string>, module: string
    --python: string, --env-vars: record = {}, --gate: record = {}
]: nothing -> list<record> {
    if (which uv | is-empty) { return [] }
    let dir = xdg data mcp $name
    let entry = $dir | path join bin $argv.0
    let key = $"($pkg)@($frozen)" + (if $python == null { "" } else { $"-py($python)" })
    let flags = if $python == null { [] } else { [--python $python] }
    let spec = mcp-stdio $entry ($argv | skip 1) $env_vars $gate
    [(exec $"($name) venv" [sh -c $MCP_VENV_BUILD $dir $frozen $pkg $module $argv.0 ...$flags] --creates ($dir | path join bin python) --key $key --undo [rm -rf $dir] --network)]
    | append (mcp-servers {$name: $spec})
}

const MCP_COMPAT_FROZEN = "2026-11-20"
# $0 the venv, $1 the cutoff date, the rest the pins
const MCP_COMPAT_BUILD = 'venv=$0 cutoff=$1 && shift && rm -rf "$venv.new" && uv venv --quiet --relocatable --system-site-packages --python /usr/bin/python3 "$venv.new" && uv pip install --quiet --python "$venv.new/bin/python" --exclude-newer "$cutoff" "$@" && rm -rf "$venv" && mv "$venv.new" "$venv"'

# Arch's python-mcp is 2.x, whose FastMCP rename broke the ghidra and semgrep servers, and misses extras like structlog:
# a venv over the system site-packages holds these pip specs, frozen at MCP_COMPAT_FROZEN, and runs the system
# script. Built beside the live venv and swapped in only when whole, as mcp-uvx does, so a failed build keeps the
# server running. Returns {python, decl}: the venv's python and the exec declaration that builds it.
export def mcp-compat [name: string, pins: list<string>]: nothing -> record {
    let py = ^python3 -c "import sys; print(f'{sys.version_info[0]}.{sys.version_info[1]}')" | str trim
    let dir = xdg data mcp-compat $name
    let version = $"($MCP_COMPAT_FROZEN)-py($py)-($pins | str join '_' | hash sha256 | str substring 0..<8)"
    let python = $dir | path join bin python
    {
        python: $python
        decl: (exec $"mcp-compat ($name)" [sh -c $MCP_COMPAT_BUILD $dir $MCP_COMPAT_FROZEN ...$pins] --creates $python --key $version --undo [rm -rf $dir] --network)
    }
}

# Forces only these keys ("" is the part before any section); --missing-only seeds absent keys only.
export def ini-merge [file: path, values: record, --missing-only, --then: list<string> = []]: nothing -> record {
    decl ini $file {edits: [{values: $values, missing_only: $missing_only}], then: $then}
}

# Installs a unit file into the layer's unit dir as name (default its own), rendered with values when given
# (file-render), optionally enabled.
export def unit-file [src: path, --name: string, --values: record, --enable, --now, --then: list<string> = []]: nothing -> list<record> {
    let name = $name | default ($src | path basename)
    let dest = unit-dir | path join $name
    let file = if $values == null { file-copy $src $dest --then $then } else { file-render $src $dest $values --then $then }
    [$file] ++ (if $enable { [(unit-enable $name --now=$now)] } else { [] })
}

# A .timer written like unit-file installs one: --calendar adds Persistent=true, --every is OnUnitActiveSec,
# --ac-power names the udev rules that stop it on battery and start it at the plug-in.
export def unit-timer [
    name: string, description: string, --calendar: string, --boot: string, --startup: string, --every: string
    --delay: string, --accuracy: string, --ac-power: string, --enable, --now
]: nothing -> list<record> {
    let ac = if $ac_power == null { [] } else {
        [
            $"# mains only: ($ac_power) stops it on battery and starts it at the plug-in, where Persistent= catches up"
            "ConditionACPower=true"
        ]
    }
    let keys = [
        [OnCalendar $calendar] [OnBootSec $boot] [OnStartupSec $startup] [OnUnitActiveSec $every]
        [Persistent (if $calendar != null { "true" })] [RandomizedDelaySec $delay] [AccuracySec $accuracy]
    ]
    let timer = $keys | where {|kv| $kv.1 != null } | each {|kv| $"($kv.0)=($kv.1)" }
    let text = ["[Unit]" $"Description=($description)" ...$ac "" "[Timer]" ...$timer "" "[Install]" "WantedBy=timers.target"]
    let file = file-text (unit-dir | path join $name) ($text | append "" | str join "\n")
    [$file] ++ (if $enable { [(unit-enable $name --now=$now)] } else { [] })
}

# Whether the layer's systemd knows unit; a template instance (foo@bar.service) checks its template.
export def unit-installed [unit: string]: nothing -> bool {
    let name = $unit | str replace --regex '^([^@]+@).*(\.[a-z]+)$' '$1$2'
    ^systemctl (layer-scope) list-unit-files --no-legend $name | complete | get stdout | str trim | is-not-empty
}

# A --then command restarting a unit, skipped while the unit is not installed yet (a fresh install); --reload reloads
# one that supports it, --if-running leaves a stopped one stopped (systemd's try- verbs still fail on a missing unit).
export def unit-restart [name: string, --reload, --if-running]: nothing -> list<string> {
    let scope = layer-scope
    let verb = $"(if $if_running { 'try-' })(if $reload { 'reload-or-' })restart"
    [sh -c $"! systemctl ($scope) cat ($name) >/dev/null 2>&1 || systemctl ($scope) ($verb) ($name)"]
}

export def unit-enable [name: string, --now]: nothing -> record {
    decl unit $name {state: enabled, now: $now}
}

export def unit-disable [name: string, --now]: nothing -> record {
    decl unit $name {state: disabled, now: $now}
}

# Enables a unit while on holds, else disables it; --now starts or stops it as well.
export def unit-switch [name: string, on: bool, --now]: nothing -> record {
    if $on { unit-enable $name --now=$now } else { unit-disable $name --now=$now }
}

# Masks a unit; --now also stops it, else every later daemon-reload warns that it changed under it.
export def unit-mask [name: string, --now]: nothing -> record {
    decl unit $name {state: masked, now: $now}
}

# Copies src as a drop-in into <unit>.d, named --name or its basename, rendered with values when given (file-render).
export def dropin [unit: string, src: path, --name: string, --values: record, --then: list<string> = []]: nothing -> record {
    let dest = unit-dir | path join $"($unit).d" ($name | default ($src | path basename))
    if $values == null { file-copy $src $dest --then $then } else { file-render $src $dest $values --then $then }
}

# A user copy of a system .desktop entry passed through edit; nothing when the app is not installed.
export def desktop-override [id: string, edit: closure]: nothing -> list<record> {
    let system = $DESKTOP_SYSTEM_DIR | path join $id
    if not ($system | path exists) { return [] }
    [(file-text (xdg data applications $id) (open --raw $system | do $edit))]
}

# A regex matching text literally.
def regex-escape []: string -> string {
    str replace --all --regex '([\\.+*?()|\[\]{}^$])' '\$1'
}

# desktop-override rewriting each Exec line that runs cmd: cmd becomes --command when given, run through `env` with
# --env-vars, and --args go before the entry's own arguments.
export def desktop-exec [id: string, cmd: string, --command: string, --args: list<string> = [], --env-vars: record = {}]: nothing -> list<record> {
    let vars = $env_vars | items {|key, value| $"($key)=($value)" }
    let prefix = if ($vars | is-empty) { [] } else { [env ...$vars] }
    let exec = [...$prefix ($command | default $cmd) ...$args] | str join " " | str replace --all "$" "$$"
    let pattern = '(?m)^Exec=' + ($cmd | regex-escape) + '( |$)'
    desktop-override $id { str replace --all --regex $pattern ($"Exec=($exec)" + '${1}') }
}

# An imperative command. Given any of --creates, --key, --done or --undo it is recorded: it is skipped once --done
# holds, or once --creates exists and --key equals the key it last ran with (each where given), and when it is no
# longer declared its --undo argv runs (from the state dir, so it outlives the module's dir). --requires: a path an
# earlier action lands (a fetch, a download), checked when it would run, so without it this waits as pending;
# --network: it downloads, so offline or on a remote's outage it waits as pending for the next apply; --timeout: its
# bound when converge's STEP_TIMEOUT is too short for it; --then: run once it went through, as a file's.
export def exec [
    name: string, argv: list<string>, --creates: path, --key: string, --done, --undo: list<string> = [], --requires: path
    --network, --timeout: duration, --then: list<string> = []
]: nothing -> record {
    decl exec $name {
        argv: $argv, creates: $creates, key: $key, done: $done, undo: $undo, requires: $requires, network: $network
        timeout: $timeout, then: $then
    }
}

# Runs one of the module's own exported commands at apply time, for logic that edits live state; --creates, --key,
# --done, --undo, --requires, --network and --timeout as exec's.
export def step [
    command: string, ...args: string, --creates: path, --key: string, --done, --undo: list<string> = [], --requires: path
    --network, --timeout: duration
]: nothing -> record {
    decl step $command {
        argv: $args, creates: $creates, key: $key, done: $done, undo: $undo, requires: $requires, network: $network
        timeout: $timeout
    }
}

# A --then argv running one of the module's own exported commands, so a reaction (a reload with its own checks) is
# module code that runs only when a declaration changed; identical ones run once per module run.
export def then-step [command: string, ...args: string]: nothing -> list<string> {
    let call = [$command ...($args | each { to nuon })] | str join " "
    [(nu-bin) --no-config-file -I $LIB_DIR -c $"use ($env.PWD | to nuon) [($command)]; ($call)"]
}

def --wrapped internal [...args: string]: nothing -> list<string> {
    [(nu-bin) --no-config-file ($env.DOTFILES | path join scripts lib internal.nu)] ++ $args
}

# Downloads url to dest checked against sha256; --extract an archive member or . for all; --in-place as file-text;
# --timeout: a download too large for STEP_TIMEOUT on a slow mirror.
export def fetch-file [url: string, sha256: string, dest: path, --mode: string = $MODE_FILE, --extract: string, --in-place, --timeout: duration]: nothing -> list<record> {
    if (fetch-file-done $sha256 $dest) { return [] }
    let extract = if $extract == null { [] } else { [--extract $extract] }
    let in_place = if $in_place { [--in-place] } else { [] }
    [(exec $"fetch ($dest)" (internal fetch file $url $sha256 $dest --mode $mode ...$extract ...$in_place) --network=(not (fetch-file-cached $sha256)) --timeout $timeout)]
}

# Checks out url at a pinned commit into dir.
export def fetch-git [url: string, commit: string, dir: path]: nothing -> list<record> {
    if (fetch-git-done $commit $dir) { return [] }
    [(exec $"fetch ($dir) at ($commit | str substring 0..11)" (internal fetch git $url $commit $dir) --network)]
}

# A system group as a sysusers.d file, created by systemd-sysusers (native, idempotent); members: the logins put in it.
export def group-system [group: string, ...members: string]: nothing -> record {
    let file = $"/etc/sysusers.d/dotfiles-($group).conf"
    let lines = [$"g ($group) -"] ++ ($members | each { $"m ($in) ($group)" })
    file-text $file ($lines | to text) --then [systemd-sysusers $file]
}

# The logins /etc/group lists in a group.
export def group-members [group: string]: nothing -> list<string> {
    open /etc/group | lines | parse "{name}:{x}:{gid}:{members}" | where name == $group | get --optional 0.members
    | default "" | split row "," | where $it != ""
}

# Drops every login /etc/group lists in group from it.
export def group-members-remove [group: string]: nothing -> list<record> {
    group-members $group | each {|member| exec $"($group) drops ($member)" [gpasswd -d $member $group] }
}

# A system group every wheel member is in.
export def group-admins [group: string]: nothing -> record {
    group-system $group ...(group-members wheel)
}

# Without --permanent it retires once undeclared.
export def user-hook [name: string, script: path, --watch: list<string>, --permanent, --no-brake]: nothing -> list<record> {
    if (layer-is-system) { error make {msg: $"user-hook ($name): a user-layer helper, its --then starts a user unit"} }
    let dir = unit-dir
    let path_unit = [
        "[Unit]" $"Description=($HOOK_WATCH_PREFIX) ($name) hook" "" "[Path]"
    ] ++ ($watch | each { $"PathChanged=($in)" }) ++ ["" "[Install]" "WantedBy=default.target"]
    let install = if $permanent { "\n[Install]\nWantedBy=default.target\n" } else { "" }
    let brake = if $no_brake { "" } else { $HOOK_BRAKE }
    let settle = if $no_brake { "" } else { $HOOK_SETTLE }
    let service = $"[Unit]\nDescription=($HOOK_RUN_PREFIX) ($name) hook\n($brake)\n[Service]\nType=oneshot\n($settle)ExecStart=(module-path $script)\n($install)"
    [
        (file-text ($dir | path join $"($name).path") ($path_unit | to text))
        (file-text ($dir | path join $"($name).service") $service --then [systemctl --user start --no-block $"($name).service"])
        (unit-enable $"($name).path" --now)
    ] ++ (if $permanent { [(unit-enable $"($name).service")] } else { [] })
}

# <dir>/<host>/<file>, so machines backing up into one repo never overwrite each other.
export def host-file [dir: path, ...file: string]: nothing -> path {
    $dir | path join (sys host | get hostname) ...$file
}

# What a restore reads: this machine's copy, else the shared seed <dir>/<file> a new machine starts from.
export def host-seed [dir: path, ...file: string]: nothing -> path {
    let own = host-file $dir ...$file
    if ($own | path exists) { $own } else { $dir | path join ...$file }
}

# Flattens a verb's output, declarations nested to any depth, a single one or null, into one list.
export def decls-flatten []: any -> list<record> {
    let value = $in
    if $value == null { return [] }
    if not (($value | describe) =~ '^(list|table)') { return [$value] }
    $value | each { decls-flatten } | flatten
}
