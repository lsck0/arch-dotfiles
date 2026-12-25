# The module API: each declaration returns a record a mod.nu verb emits; converge.nu applies the difference.

export use log.nu [log-info log-note log-warn log-err log-debug]
export use profile.nu [profile-has profile-load profile-owner]
export use platform.nu [platform-has display-xwayland-scale gpu-list monitors-live monitors-main monitors-xwayland-scale]
export use json.nu [json-set json-delete]
export use secrets.nu [
    secret-file-generate secret-is-plaintext secret-path secret-seed-guard secret-seed-mark SECRET_SEED_MARKER owner-unlocked
    system-secret
]
use fetch.nu [fetch-file-done fetch-file-cached fetch-git-done]
use proc.nu [succeeds]
use state.nu [nu-bin flag layer-system LIB_DIR HOOK_WATCH_PREFIX HOOK_RUN_PREFIX ADMIN_GROUP]
# what a module may read of the engine's state, and the text and file primitives
export use state.nu [
    dir-create xdg command-exists home python-minor open-or-empty tmp-dir-run cache-dir env-file-load file-trim file-raw file-lines
    text-render sqlite-snapshot process-running unit-active group-exists recorded-hashes SYSTEM_STATE SYSTEM_REPO EXIT_PENDING
    SECRETS_ISSUE save-atomic
]
export use ../../configs/core/wallust/scripts/palette.nu [palette-load]
export use preserve.nu [preserve-once]

export const DECL_KEYS = [kind target source content mode generated inplace edits state now argv creates key done undo requires then network timeout]
export const DECL_KINDS = [file link json ini unit exec step unreadable]
# a module's option gating the MCP server it registers: `mcp: $MCP_OPTION`
export const MCP_OPTION = {
    type: bool, default: true, doc: "Register its MCP server with the coding agents; off, no agent session starts it"
    label: "MCP server"
}
const MODE_FILE = "644"
const BIN_DIR = ".local/bin"
const PACKAGE_SYSUSERS_DIR = "/usr/lib/sysusers.d"
const DESKTOP_SYSTEM_DIR = "/usr/share/applications"
const DESKTOP_ENTRY = "[Desktop Entry]"
# each agent harness skills-link and mcp-servers serve, by its command, with its home dir
const AGENT_HOMES = {claude: ".claude", copilot: ".copilot", gemini: ".gemini", hermes: ".hermes"}
# an app rewriting a watched path in bursts would retrigger its hook in a loop
const HOOK_BRAKE = "StartLimitIntervalSec=1min\nStartLimitBurst=20\n"
# a burst settles before the hook reads, so it sees the last write instead of tripping the brake
const HOOK_SETTLE = "ExecStartPre=/usr/bin/sleep 2\n"
const MCP_GATE = path self ../mcp-gate.py
const MCP_LOCK_KEY_LENGTH = 16
const MCP_COMPAT_FROZEN = "2026-11-20"
const UDEV_RULES_DIR = "/etc/udev/rules.d"
const SUDOERS_DIR = "/etc/sudoers.d"
const AC_RULES_PRIORITY = "99"
const AC_SUPPLY_MATCH = 'SUBSYSTEM=="power_supply", ATTR{type}=="Mains"'
const AC_SYSTEMCTL = "/usr/bin/systemctl --no-block"
# unit-sandbox's drop-in: no home, read-only system, no privilege gain, kernel and cgroup state untouchable
const SANDBOX = [
    ProtectSystem=strict ProtectHome=yes PrivateTmp=yes NoNewPrivileges=yes ProtectKernelTunables=yes ProtectKernelLogs=yes
    ProtectKernelModules=yes ProtectControlGroups=yes RestrictSUIDSGID=yes RestrictRealtime=yes LockPersonality=yes
]

def decl [kind: string, target: string, fields: record]: nothing -> record {
    {
        kind: $kind target: $target source: null content: null mode: $MODE_FILE generated: false inplace: false edits: []
        state: null now: false argv: [] creates: null key: null done: false undo: [] requires: null then: [] network: false timeout: null
    } | merge $fields
}

# The --then merging an X resources file into the running Xwayland, none while no X display is reachable (a dot run
# over ssh or from a unit without DISPLAY): hyprland_autostart.lua merges every wal/*.Xresources at the next login.
export def xrdb-merge-then [file: path]: nothing -> list<string> {
    if not (process-running Xwayland) { return [] }
    if ($env.DISPLAY? | is-empty) {
        log-debug $"($file | path basename): no X display here, merged into Xwayland at the next login"
        return []
    }
    [xrdb -nocpp -merge $file]
}

# The X11 scale of the compositor this module reads (meta.reads): option, else its monitors', else form factor's.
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

# systemctl's scope flag for the running layer.
def layer-scope []: nothing -> string {
    if (layer-system) { "--system" } else { "--user" }
}

# key set to value, left out while value is empty.
def set-nonempty [key: string, value: any]: record -> record {
    if ($value | is-empty) { $in } else { $in | upsert $key $value }
}

# The systemd unit dir of the running layer: /etc/systemd/system for the system layer, else the user's.
export def unit-dir []: nothing -> path {
    if (layer-system) { "/etc/systemd/system" } else { xdg config systemd user }
}

# Copies src to dest as a managed file; --then runs once dest changed, or was removed once undeclared (a restart, a
# reload); --in-place as file-text.
export def file-copy [src: path, dest: path, --mode: string = $MODE_FILE, --in-place, --then: list<string> = []]: nothing -> record {
    decl file $dest {source: (module-path $src), mode: $mode, inplace: $in_place, then: $then}
}

# A system verb's declaration decided by a root-only path: an unprivileged plan keeps the record, root errors.
export def root-decides [path: path]: nothing -> record {
    decl unreadable $path {}
}

# --generated is overwritten without a drift check whenever its module runs; --in-place keeps the inode for watchers.
export def file-text [
    dest: path, content: string, --mode: string = $MODE_FILE, --generated, --in-place, --then: list<string> = []
]: nothing -> record {
    decl file $dest {content: $content, mode: $mode, generated: $generated, inplace: $in_place, then: $then}
}

# Writes src to dest with each @key@ replaced by its value (text-render).
export def file-render [
    src: path, dest: path, values: record, --mode: string = $MODE_FILE, --generated, --then: list<string> = []
]: nothing -> record {
    decl file $dest {content: (open --raw $src | text-render $values), mode: $mode, generated: $generated, then: $then}
}

# src copied to dest, or rendered with values when given.
def file-from [src: path, dest: path, values: any, then: list<string>]: nothing -> record {
    if $values == null { file-copy $src $dest --then $then } else { file-render $src $dest $values --then $then }
}

# dirs appended to PATH for the session through environment.d, which zshenv sources too, not only an interactive zsh
export def env-path-append [name: string, ...dirs: path]: nothing -> record {
    file-text (xdg config environment.d $"($name).conf") $"PATH=${PATH}:($dirs | str join ':')\n"
}

# dir created or narrowed to 0700, for an app that writes its secrets 0644 into it.
export def dir-private [dir: path]: nothing -> record {
    let private = ($dir | path exists) and (ls --long --directory $dir | get 0.mode) == "rwx------"
    exec $"private ($dir)" [install -d -m 700 $dir] --done=$private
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

# Installs src into /etc/udev/rules.d, reloading and triggering via udev-reload; --then replaces that reload.
export def --wrapped udev-rules [src: path, ...trigger: string, --then: list<string>]: nothing -> record {
    file-copy $src ($UDEV_RULES_DIR | path join ($src | path basename)) --then ($then | default (udev-reload ...$trigger))
}

# Installs src into /etc/sudoers.d as name once visudo parses it: a broken drop-in locks every admin out.
export def sudoers-dropin [src: path, name: string]: nothing -> record {
    if not (succeeds visudo -cf $src) { error make {msg: $"sudoers: ($src) does not parse, nothing installed"} }
    file-copy $src ($SUDOERS_DIR | path join $name) --mode 440
}

# Installs src into /etc/polkit-1/rules.d as name (default its own), rendered with values when given (file-render).
export def polkit-rules [src: path, --name: string, --values: record]: nothing -> record {
    let dest = $"/etc/polkit-1/rules.d/($name | default ($src | path basename))"
    file-from $src $dest $values []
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

# A step's body: links live to its ~/sync copy while live is absent, empty or (--same) identical; never fills ~/sync.
export def sync-link [live: path, synced: path, who: string, --same]: nothing -> nothing {
    if ($live | path type) == symlink or not ($synced | path exists) { return }
    let empty = not ($live | path exists) or (ls $live | is-empty)

    if not $empty and not ($same and (^diff -rq $live $synced | complete).exit_code == 0) {
        print $"note: ($who): ($live) holds data: merge it into ($synced) by hand, then dot apply links it"
        return
    }

    rm --recursive --force $live   # absent, empty or identical to the synced copy, checked above
    dir-create ($live | path dirname)
    ^ln -s $synced $live
}

# Links each script into ~/.local/bin under its stem, after prefix when a generic stem needs its tool's name.
export def link-commands [...files: path, --prefix: string = ""]: nothing -> list<record> {
    $files | each {|file| file-link $file ($nu.home-dir | path join $BIN_DIR $"($prefix)($file | path parse | get stem)") }
}

# The module's config/aliases.{nu,zsh}, dropped into nushell's user autoload dir and core/zsh's conf.d as <name>.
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

# Sets whole keys in a desktop entry's [Desktop Entry] group, never in a [Desktop Action] group.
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

# A spec with `gate: {probe, app}` runs through mcp-gate.py: a toolless stub while the app is down, never a failure.
def mcp-gated [name: string]: any -> any {
    let spec = $in
    if $spec == null or $spec.gate? == null { return $spec }
    let head = [$MCP_GATE --probe $spec.gate.probe --app $spec.gate.app --name $name]
    let args = if $spec.type? == http { $head ++ [--url $spec.url] } else { $head ++ [-- $spec.command] ++ ($spec.args? | default []) }
    # headers through the environment, which only the owner reads, not argv, which every local user does
    let headers = $spec.headers? | default {}
    let environment = $spec.env? | default {} | set-nonempty MCP_GATE_HEADERS (if ($headers | is-not-empty) { $headers | to json -r })

    # -I -S: no site-packages or user paths, the gate needs the standard library only and starts smaller
    {type: stdio, command: python3, args: ([-I -S] ++ $args)} | set-nonempty env $environment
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

# Registers MCP servers (name -> spec, null drops) with every agent; hermes gets a json, as it rewrites its own yaml.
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

# An npm MCP server's dependencies: dir's package.json and lock installed into prefix by `npm ci` on a lock change.
# --bin also registers node_modules/.bin/<bin> as the server (--server, default name); unwanted, nothing installs and
# that registration is dropped.
export def mcp-npm [
    name: string, dir: path, prefix: path, --ignore-scripts
    --bin: string, --args: list<string> = [], --env-vars: record = {}, --server: string, --wanted = true
]: nothing -> list<record> {
    let lock = $dir | path join package-lock.json
    let node_modules = $prefix | path join node_modules
    let spec = if $wanted and $bin != null { mcp-stdio ($node_modules | path join .bin $bin) $args $env_vars {} }
    let registered = if $bin == null { [] } else { mcp-servers {($server | default $name): $spec} }
    if not $wanted { return $registered }

    [
        (file-copy ($dir | path join package.json) ($prefix | path join package.json))
        (file-copy $lock ($prefix | path join package-lock.json))
        (exec $"($name)-install" [npm ci ...(flag ignore-scripts $ignore_scripts) --no-audit --no-fund --prefix $prefix] --creates $node_modules
            --key (open --raw $lock | hash sha256 | str substring 0..<$MCP_LOCK_KEY_LENGTH) --undo [rm -rf $node_modules] --network)
    ] ++ $registered
}

# $0 the venv, $1 the cutoff date, $2 "system" for the system python's site-packages, $3 uv venv's --python, $4 a module
# that must import, $5 its python -W filter, $6 a command bin/ must hold ("" skips each), the rest the packages
const VENV_BUILD = 'venv=$0 cutoff=$1 system=$2 python=$3 module=$4 warnings=$5 entry=$6 && shift 6 &&
    rm -rf "$venv.new" &&
    uv venv --quiet --relocatable ${system:+--system-site-packages --python /usr/bin/python3} ${python:+--python "$python"} "$venv.new" &&
    uv pip install --quiet --python "$venv.new/bin/python" --exclude-newer "$cutoff" "$@" &&
    { [ -z "$module" ] || "$venv.new/bin/python" ${warnings:+-W "$warnings"} -c "import $module"; } &&
    { [ -z "$entry" ] || test -x "$venv.new/bin/$entry"; } &&
    rm -rf "$venv" && mv "$venv.new" "$venv"'

# A uv venv in dir with packages, deps frozen at <frozen>; a rebuild swaps in only when whole, a failed one keeps it.
# Without --python it runs the system python, never the newest uv-managed one a third tool happened to fetch; that and
# --system-site (over the system python's site-packages) rebuild it on a minor python upgrade.
export def venv-frozen [
    name: string, dir: path, frozen: string, packages: list<string>
    --system-site, --python: string, --import: string, --warning-filter: string, --entry: string
]: nothing -> record {
    let on_system = $system_site or $python == null
    let python_key = if $python == null { "" } else { $"-py($python)" }
    let system_key = if $on_system { $"-system(python-minor)" } else { "" }
    let key = $"($packages | str join ' ')@($frozen)($python_key)($system_key)"
    let system = if $system_site { "system" } else { "" }
    # --system-site names /usr/bin/python3 itself in VENV_BUILD
    let python = if $python == null and not $system_site { "/usr/bin/python3" } else { $python | default "" }
    let checks = [($import | default "") ($warning_filter | default "") ($entry | default "")]
    let argv = [sh -c $VENV_BUILD $dir $frozen $system $python ...$checks ...$packages]

    exec $name $argv --creates ($dir | path join bin python) --key $key --undo [rm -rf $dir] --network
}

# A PyPI MCP server in its own venv (venv-frozen), its module imported and its entry point there before it swaps in.
export def mcp-uvx [
    name: string, pkg: string, frozen: string, argv: list<string>, module: string
    --python: string, --env-vars: record = {}, --gate: record = {}
]: nothing -> list<record> {
    if not (command-exists uv) { return [] }
    let dir = xdg data mcp $name
    let spec = mcp-stdio ($dir | path join bin $argv.0) ($argv | skip 1) $env_vars $gate

    [(venv-frozen $"($name) venv" $dir $frozen [$pkg] --python $python --import $module --entry $argv.0)]
    | append (mcp-servers {$name: $spec})
}

# A venv over system site-packages with pins, for servers Arch's python-mcp 2.x broke; returns {python, decl}.
export def mcp-compat [name: string, pins: list<string>]: nothing -> record {
    let dir = xdg data mcp-compat $name
    {python: ($dir | path join bin python), decl: (venv-frozen $"mcp-compat ($name)" $dir $MCP_COMPAT_FROZEN $pins --system-site)}
}

# Forces only these keys ("" is the part before any section); --missing-only seeds absent keys only.
export def ini-merge [file: path, values: record, --missing-only, --then: list<string> = []]: nothing -> record {
    decl ini $file {edits: [{values: $values, missing_only: $missing_only}], then: $then}
}

# Installs a unit file into the layer's unit dir as name (default its own), rendered with values (file-render).
export def unit-file [src: path, --name: string, --values: record, --enable, --now, --then: list<string> = []]: nothing -> list<record> {
    let name = $name | default ($src | path basename)
    let dest = unit-dir | path join $name
    [(file-from $src $dest $values $then)] ++ (if $enable { [(unit-enable $name --now=$now)] } else { [] })
}

# The udev rule stopping units on battery and starting them at the plug-in: <priority>-<name>-ac.rules, system only.
export def ac-power-rules [name: string, ...units: string]: nothing -> record {
    if not (layer-system) { error make {msg: $"ac-power-rules ($name): udev rules are system layer only"} }
    let rule = {|online: int, verb: string|
        $"($AC_SUPPLY_MATCH), ATTR{online}==\"($online)\", RUN+=\"($AC_SYSTEMCTL) ($verb) ($units | str join ' ')\""
    }

    let text = [
        $"# ($units | str join ' ') on mains only \(ConditionACPower\): stopped on battery, started again at the plug-in"
        (do $rule 0 stop)
        (do $rule 1 start)
    ]

    file-text ($UDEV_RULES_DIR | path join (ac-power-rules-name $name)) ($text | append "" | str join "\n") --then (udev-reload)
}

def ac-power-rules-name [name: string]: nothing -> string {
    $"($AC_RULES_PRIORITY)-($name)-ac.rules"
}

# A .timer like unit-file: --calendar adds Persistent=true, --every is OnUnitActiveSec, --ac-power: off on battery.
# --service also installs services/<stem>.service, rendered with --values.
export def unit-timer [
    name: string, description: string, --calendar: string, --boot: string, --startup: string, --every: string
    --delay: string, --accuracy: string, --ac-power, --enable, --now, --service, --values: record
]: nothing -> list<record> {
    let stem = $name | str replace --regex '\.timer$' ''

    let ac = if not $ac_power { [] } else {
        [
            $"# mains only: (ac-power-rules-name $stem) stops it on battery and starts it at the plug-in, where Persistent= catches up"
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
    let rules = if $ac_power { [(ac-power-rules $stem $name)] } else { [] }
    let service = if $service { unit-file $"services/($stem).service" --values $values } else { [] }

    $service ++ [$file] ++ $rules ++ (if $enable { [(unit-enable $name --now=$now)] } else { [] })
}

# The SANDBOX drop-in <unit>.d/sandbox.conf; a unit needing ProtectHome=tmpfs or read-only keeps its block inline.
export def unit-sandbox [unit: string, --then: list<string> = []]: nothing -> record {
    file-text (unit-dir | path join $"($unit).d" sandbox.conf) (["[Service]" ...$SANDBOX ""] | str join "\n") --then $then
}

# Whether the layer's systemd knows unit; a template instance (foo@bar.service) checks its template.
export def unit-installed [unit: string]: nothing -> bool {
    let name = $unit | str replace --regex '^([^@]+@).*(\.[a-z]+)$' '$1$2'
    ^systemctl (layer-scope) list-unit-files --no-legend $name | complete | get stdout | str trim | is-not-empty
}

# A --then restarting a unit, skipped while not installed (try- verbs fail on a missing unit); --reload, --if-running.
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
    file-from $src $dest $values $then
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

# desktop-override for each Exec line running cmd: swaps in --command, wraps --env-vars via `env`, prepends --args.
export def desktop-exec [id: string, cmd: string, --command: string, --args: list<string> = [], --env-vars: record = {}]: nothing -> list<record> {
    let vars = $env_vars | items {|key, value| $"($key)=($value)" }
    let prefix = if ($vars | is-empty) { [] } else { [env ...$vars] }
    let exec = [...$prefix ($command | default $cmd) ...$args] | str join " " | str replace --all "$" "$$"
    let pattern = '(?m)^Exec=' + ($cmd | regex-escape) + '( |$)'

    desktop-override $id { str replace --all --regex $pattern ($"Exec=($exec)" + '${1}') }
}

# An imperative command, recorded when given --creates, --key, --done or --undo.
export def exec [
    name: string
    argv: list<string>
    --creates: path # skipped once it exists and --key is unchanged
    --key: string # reruns when it changes
    --done # skipped while true
    --undo: list<string> = [] # runs from the state dir once no longer declared
    --requires: path # an earlier action's output; pending until it exists
    --network # downloads: pending while offline or a remote is down
    --timeout: duration # when converge's STEP_TIMEOUT is too short
    --then: list<string> = [] # runs once it went through
]: nothing -> record {
    decl exec $name {
        argv: $argv, creates: $creates, key: $key, done: $done, undo: $undo, requires: $requires, network: $network
        timeout: $timeout, then: $then
    }
}

# Runs one of the module's own exported commands at apply time, for logic editing live state; flags as exec's.
export def step [
    command: string, ...args: string, --creates: path, --key: string, --done, --undo: list<string> = [], --requires: path
    --network, --timeout: duration
]: nothing -> record {
    exec $command $args --creates $creates --key $key --done=$done --undo $undo --requires $requires --network=$network --timeout $timeout
    | merge {kind: step}
}

# A --then argv running one of the module's own exported commands; identical ones run once per module run.
export def then-step [command: string, ...args: string]: nothing -> list<string> {
    let call = [$command ...($args | each { to nuon })] | str join " "
    [(nu-bin) --no-config-file -I $LIB_DIR -c $"use ($env.PWD | to nuon) [($command)]; ($call)"]
}

def --wrapped internal [...args: string]: nothing -> list<string> {
    [(nu-bin) --no-config-file ($env.DOTFILES | path join scripts lib internal.nu)] ++ $args
}

# Downloads url to dest checked against sha256; --extract a member or . for all; --in-place as file-text.
export def fetch-file [
    url: string, sha256: string, dest: path
    --mode: string = $MODE_FILE, --extract: string, --in-place, --timeout: duration
]: nothing -> list<record> {
    let extract = if $extract == null { [] } else { [--extract $extract] }
    let done = fetch-file-done $sha256 $dest
    let argv = internal fetch file $url $sha256 $dest --mode $mode ...$extract ...(flag in-place $in_place)
    let network = not $done and not (fetch-file-cached $sha256)
    [(exec $"fetch ($dest)" $argv --creates $dest --key (fetch-key $sha256 $done) --done=$done --network=$network --timeout $timeout)]
}

# Checks out url at a pinned commit into dir.
export def fetch-git [url: string, commit: string, dir: path]: nothing -> list<record> {
    let done = fetch-git-done $commit $dir
    [(exec $"fetch ($dir) at ($commit | str substring 0..11)" (internal fetch git $url $commit $dir) --creates $dir
        --key (fetch-key $commit $done) --done=$done --network=(not $done))]
}

# A fetch is declared even when done: --creates records dest, so a dest deleted later re-evaluates its module. Only
# --done may say done: a due fetch's key never equals the recorded one, which the pass after it ran rewrites as done,
# else an existing dest and the same pin would skip a checkout that moved off its commit.
def fetch-key [pin: string, done: bool]: nothing -> string {
    $"($pin) (if $done { 'done' } else { 'due' })"
}

# group-system's sysusers.d file, for a step that must create the group before the module's then-hooks run.
export def group-system-file [group: string]: nothing -> path { $"/etc/sysusers.d/dotfiles-($group).conf" }

# A system group as a sysusers.d file, created by systemd-sysusers (native, idempotent); members: the logins put in it.
export def group-system [group: string, ...members: string]: nothing -> record {
    let file = group-system-file $group
    # a package's own line (kismet's gid 315) stands: ours would sort first, win, and warn of the conflict each run
    let declare = if (group-packaged $group) { [] } else { [$"g ($group) -"] }
    let lines = $declare ++ ($members | each { $"m ($in) ($group)" })

    file-text $file ($lines | to text) --then [systemd-sysusers $file]
}

# True when an installed package's sysusers.d file declares the group.
def group-packaged [group: string]: nothing -> bool {
    glob $"($PACKAGE_SYSUSERS_DIR)/*.conf" | any {|f| open --raw $f | lines | any { $in =~ $'^g\s+($group)\s' } }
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

# A system group every admin (wheel member) is in.
export def group-admins [group: string]: nothing -> record {
    group-system $group ...(group-members $ADMIN_GROUP)
}

# Runs script as a user oneshot whenever a --watch path changes, braked against bursts unless --no-brake;
# --permanent also runs it at every login.
export def user-hook [name: string, script: path, --watch: list<string>, --permanent, --no-brake]: nothing -> list<record> {
    if (layer-system) { error make {msg: $"user-hook ($name): a user-layer helper, its --then starts a user unit"} }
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
