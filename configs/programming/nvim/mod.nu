use std/assert
use module.nu *
use ../../core/wallust/scripts/editor.nu [editor-roles]
use ../../core/wallust/scripts/font.nu [font-load]
use ../../core/wallust/scripts/palette.nu [palette-rgb rgb-to-hex]

const QUIET_GIT = [GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=advice.detachedHead GIT_CONFIG_VALUE_0=false]
# a cond that reads the terminal (image.nvim) holds in these runs, so their plugins are cloned and built here
const PREFETCH = [--cmd "lua vim.g.dot_prefetch = true"]
const COMMIT = '^[0-9a-f]{40}$'

# desktop/applications: <M-v> dictation transcribes the language its SUPER+ALT+v does
export const meta = {
    reads: [desktop/applications]
    packages: {
        pacman: [
            ggml-vulkan inotify-tools lua54 luarocks namcap neovide neovim python-pynvim tree-sitter-cli whisper-cpp
        ]
    }
}

export const options = {
    spell_languages: {
        type: list<string>
        default: [en]
        doc: "Spell-check languages of prose buffers (markdown, tex, commits), e.g. en, de; nvim offers to download a missing one"
        label: "Spell languages"
        scope: user
    }
}

# lib/dot_options.lua reads it, its defaults when the file is absent
const OPTIONS_FILE = "dot-options.json"
# desktop/applications.dictation_language's default, and lib/dot_options.lua's
const DICTATION_DEFAULT = "auto"

const TREESITTER_TIMEOUT_MS = 600000
# every plugin clone, then the mason tools and the parsers compiled one by one
const PREFETCH_TIMEOUT = 45min
const INSTALL_PASSES = 2
const THEME_MARKER = "wal/nvim_theme"
# a hung nvim (stopped job, blocking prompt) must not hold up the theme switch
const THEME_PUSH_TIMEOUT = 5sec
# colors/wal.lua reads it
const THEME_ROLES = "wal/nvim-roles.json"
# options.lua reads it: font.json exists only once a font was set, the default is font.nu's
const THEME_FONT = "wal/nvim-font.json"
# shared with desktop/applications; huggingface serves it by commit, its lfs oid is the sha256
const WHISPER_MODEL_PIN = path self config/whisper-model.json

# lazy skips a plugin whose cond is false (a probe or prefetch makes the terminal ones true): its pin is never cloned
const COND_LUA = '
local found, cfg = pcall(require, "lazy.core.config")
if not found then return end
local names = {}
for name, p in pairs(cfg.plugins) do
    local ok = p.cond == nil or p.cond
    if type(p.cond) == "function" then
        local success, result = pcall(p.cond, p)
        ok = not success or result
    end
    if ok then table.insert(names, name) end
end
io.write(table.concat(names, "\n"))
'

# Null for a partial clone (interrupted restore) that lacks HEAD, the loose ref and packed-refs alike.
def head-commit [git: path]: nothing -> any {
    assert (($git | path basename) == ".git") $"head-commit: ($git) is a worktree, not its git dir"
    let head_file = $git | path join HEAD
    if not ($head_file | path exists) { return null }
    let head = open --raw $head_file | str trim
    if not ($head | str starts-with "ref: ") { return $head }
    let ref = $head | str substring 5..
    let loose = $git | path join $ref
    if ($loose | path exists) { return (open --raw $loose | str trim) }
    let packed = $git | path join packed-refs
    if not ($packed | path exists) { return null }

    open --raw $packed | lines | parse "{sha} {name}" | where name == $ref | get --optional 0.sha
}

# A false cond means correctly absent, not stale.
def plugins-enabled []: nothing -> list<string> {
    let declared = $QUIET_GIT.0 | split row "=" | last | into int
    let given = $QUIET_GIT | where $it starts-with "GIT_CONFIG_KEY_" | length
    assert equal $given $declared $"nvim: git reads ($declared) of the ($given) settings in QUIET_GIT"

    let names = ^env ...$QUIET_GIT nvim --headless --cmd "lua vim.g.dot_probe = true" -c $"lua ($COND_LUA)" -c "qa" | lines
    assert equal ($names | uniq) $names "plugins-enabled: lazy keys its plugins by name, and one came twice"
    $names
}

export def plugins-stale []: nothing -> list<string> {
    let pins = open config/lazy-lock.json
    assert ($pins | is-not-empty) "plugins-stale: lazy-lock.json pins nothing, so every plugin would pass"
    let unpinned = $pins | items {|name, pin| if $pin.commit !~ $COMMIT { $name } } | compact
    assert ($unpinned | is-empty) $"plugins-stale: no full commit in lazy-lock.json for ($unpinned)"
    # without lazy the probe loads no plugin spec, so none would count as enabled
    if not (xdg data nvim lazy lazy.nvim .git | path exists) { return ($pins | columns) }
    let enabled = plugins-enabled

    $pins | items {|name, pin|
        if $name not-in $enabled { return null }
        let git = xdg data nvim lazy $name .git
        if not ($git | path exists) or (head-commit $git) != $pin.commit { $name }
    } | compact
}

# what the probe below reports: a mason package, a treesitter parser, a mason package no longer listed
const TOOL_KINDS = [mason parser unlisted]
# Missing mason packages and parsers, as "<kind> <name>" lines.
const MISSING_LUA = '
local data = vim.fn.stdpath("data")
local function report(kind, names, path)
    for _, name in ipairs(names) do
        if not vim.uv.fs_stat(data .. path:format(name)) then
            io.write(kind, " ", name, "\n")
        end
    end
end
report("mason", require("lib.mason_packages"), "/mason/packages/%s/mason-receipt.json")
-- a pin moved since the install: the receipt stays, so only its version tells
for name, pin in pairs(require("lib.mason_packages").pins) do
    local receipt = io.open(data .. "/mason/packages/" .. name .. "/mason-receipt.json")
    if receipt then
        local installed = vim.json.decode(receipt:read("*a")).source.id:match("@([^@]+)$")
        receipt:close()
        if installed ~= pin then io.write("mason ", name, "\n") end
    end
end
report("parser", require("lib.treesitter_parsers"), "/site/parser/%s.so")
-- installed but no longer listed: a package dropped from lib.mason_packages stays until removed
local listed = {}
for _, name in ipairs(require("lib.mason_packages")) do listed[name] = true end
for name, kind in vim.fs.dir(data .. "/mason/packages") do
    if kind == "directory" and not listed[name] then io.write("unlisted ", name, "\n") end
end
'

def config-linked []: nothing -> bool {
    assert ("config" | path exists) $"config-linked: ($env.PWD) is not the module's directory"
    (xdg config nvim | path expand) == ($env.PWD | path join config | path expand)
}

# before the first apply links the config there is no lib to read: nothing counts as missing yet
def tools-missing []: nothing -> table<kind: string, name: string> {
    if not (config-linked) { return [] }
    let run = ^nvim --headless --cmd "lua vim.g.dot_probe = true" -c $"lua ($MISSING_LUA)" -c "qa" | complete

    # nvim exits 0 on a lua error and only prints it (E5108)
    if $run.exit_code != 0 or ($run.stderr | str trim | is-not-empty) {
        error make {msg: $"the mason and parser probe failed \(exit ($run.exit_code)\): ($run.stderr | str trim)"}
    }

    $run.stdout | lines | parse "{kind} {name}"
    let tools = $run.stdout | lines | parse "{kind} {name}"
    let strange = $tools | where kind not-in $TOOL_KINDS
    assert ($strange | is-empty) $"tools-missing: MISSING_LUA reported ($strange | to nuon)"
    assert equal ($tools | uniq) $tools "tools-missing: the probe reported a tool twice"
    $tools
}

def install-commands [missing: table]: nothing -> list<string> {
    let kinds = $missing | get kind | uniq
    let unlisted = $missing | where kind == unlisted | get name

    let commands = [
        ...(if "parser" in $kinds { ["+TSInstallSync"] } else { [] })
        ...(if "mason" in $kinds { ["+MasonToolsInstallSync"] } else { [] })
        ...(if ($unlisted | is-empty) { [] } else { [$"+MasonUninstall ($unlisted | str join ' ')"] })
    ]
    assert equal ($commands | length) ($kinds | length) $"install-commands: ($kinds) got ($commands)"
    $commands
}

# a link, not copies: lazy writes lazy-lock.json and zg the spell word lists back into the config dir
export def link [cfg: record] {
    let restore = if (plugins-stale | is-not-empty) { ["+Lazy! restore"] } else { install-commands (tools-missing) }
    let config = xdg config nvim
    # before the first link the probes read no config, so only the step itself can tell what is missing
    let linked = config-linked
    # desktop/applications' default when its group is off on this platform
    let dictation = $cfg.deps."desktop/applications"?.dictation_language? | default $DICTATION_DEFAULT
    let picked = {spell_languages: $cfg.spell_languages, dictation_language: $dictation}
    let defaults = {spell_languages: $options.spell_languages.default, dictation_language: $DICTATION_DEFAULT}
    let model = open $WHISPER_MODEL_PIN
    assert ($model.commit =~ $COMMIT) $"nvim: whisper-model.json's commit is ($model.commit)"
    assert ($model.sha256 =~ '^[0-9a-f]{64}$') $"nvim: whisper-model.json's sha256 is ($model.sha256)"
    assert equal ($model.file | path basename) $model.file "nvim: whisper-model.json's file is a path"
    # molten writes a kernel's connection file there and never creates it; only a jupyter server run does
    let jupyter_runtime = xdg data jupyter runtime

    [
        (file-link config $config)
        (dir-private $jupyter_runtime)
        (if $picked != $defaults {
            file-text (xdg data nvim $OPTIONS_FILE) $"($picked | to json --indent 2)\n"
        })
        (fetch-file $"https://huggingface.co/ggerganov/whisper.cpp/resolve/($model.commit)/($model.file)" $model.sha256
            (xdg data whisper-cpp $model.file))
        (step prefetch --done=(($restore | is-empty) and $linked) --network --timeout $PREFETCH_TIMEOUT ...$restore)
    ]
}

# One headless nvim run, stderr kept back: nvim exits 0 on a failed fetch, so the pin and tool checks report it.
def nvim-run [commands: list<string>]: nothing -> nothing {
    assert ($commands | is-not-empty) "nvim-run: a run without commands does nothing"
    let files = $commands | where not ($it starts-with "+")
    assert ($files | is-empty) $"nvim-run: nvim would open these as files: ($files)"
    ^env ...$QUIET_GIT nvim --headless ...$PREFETCH ...$commands "+qa" | complete | ignore
}

# Restore the plugins; nvim exits 0 even when every fetch failed, so the pins tell.
export def prefetch [...restore: string]: nothing -> nothing {
    # unlinked, tools-missing reports nothing and the step would pass with no tool installed
    assert (config-linked) "prefetch: nvim's config is not this module's"
    if ($restore | is-not-empty) { nvim-run $restore }
    # on a fresh install the plan ran before the config link existed, so the restore was never asked for
    if (plugins-stale | is-not-empty) { nvim-run ["+Lazy! restore"] }
    let stale = plugins-stale

    if ($stale | is-not-empty) {
        error make {msg: $"($stale | length) plugins are not at their lazy-lock.json pin after the restore: ($stale | str join ' ')"}
    }

    # a fresh session per pass: one that just cloned mason and treesitter has not loaded them
    for _ in 1..$INSTALL_PASSES {
        let pending = tools-missing
        if ($pending | is-empty) { break }
        nvim-run (install-commands $pending)
    }

    let missing = tools-missing | where kind != unlisted

    if ($missing | is-not-empty) {
        let names = $missing | each { $'($in.kind)/($in.name)' } | str join ' '
        let reasons = mason-errors ($missing | where kind == mason | get name)
        let summary = $"($missing | length) tools are not installed after the restore \(:checkhealth nvim-treesitter\)"
        error make {msg: $"($summary): ($names)($reasons)"}
    }
}

# Mason's own reason for each package it failed, the last of its log's lines naming it.
def mason-errors [names: list<string>]: nothing -> string {
    assert equal ($names | uniq) $names "mason-errors: a package is asked for twice"
    let log = xdg state nvim mason.log
    if ($names | is-empty) or not ($log | path exists) { return "" }
    let failed = open --raw $log | lines | parse --regex 'Installation failed for Package\(name=(?<name>[^)]+)\) error=(?<error>.*)$'
    let reasons = $names | each {|n| $failed | where name == $n | last 1 | each { $"($n): ($in.error)" } } | flatten

    if ($reasons | is-empty) { $"; ($log) names no reason" } else { $"; mason: ($reasons | str join '; ')" }
}

# The roles on the raw background: nvim draws none of its own and shows the terminal's.
export def theme [cfg: record, wallpaper: string] {
    let p = palette-rgb nvim

    let roles = if $p != null {
        let ansi = $p | select c0 c1 c2 c3 c4 c5 c6 c7 c8 c9 c10 c11 c12 c13 c14 c15 | update cells { rgb-to-hex --prefix "#" }
        let unreadable = $ansi | columns | where {|c| ($ansi | get $c) !~ '(?i)^#[0-9a-f]{6}$' }
        assert ($unreadable | is-empty) $"nvim theme: no #rrggbb for ($unreadable | each {|c| $'($c)=($ansi | get $c)' })"
        file-text (xdg cache $THEME_ROLES) $"($p | editor-roles $p.bg | insert ansi $ansi | to json --indent 2)\n" --generated
    }
    let face = font-load | select mono size
    assert ($face.mono != "") "nvim theme: font-load resolved no mono family"
    assert ($face.size > 0) $"nvim theme: a font size of ($face.size)"
    let font = file-text (xdg cache $THEME_FONT) $"($face | to json)\n" --generated

    [$roles $font (step theme-push)]
}

export def theme-push []: nothing -> nothing {
    let name = xdg cache $THEME_MARKER
    if not ($name | path exists) { return }
    let expr = $"luaeval\('require\(\"theme\"\).apply\(\"(open --raw $name | str trim)\"\)'\)"

    for server in (glob (xdg runtime "nvim.*")) {
        let push = ^timeout ($THEME_PUSH_TIMEOUT / 1sec) nvim --server $server --remote-expr $expr | complete
        # E247: a socket whose nvim is gone
        if $push.exit_code != 0 and $push.stderr !~ 'E247' {
            log-warn $"nvim: ($server) kept its colours, exit ($push.exit_code): ($push.stderr | lines | first 1 | str join)"
        }
    }
}

# A plugin or the mason registry moves only to what upstream served this long ago, so a hijacked release has a week to
# be caught before it runs here. A commit's date is the pusher's to set: a plugin's clock is when this machine saw it.
const UPDATE_COOLDOWN = 7day
# {plugin: [{commit, seen}]}: the upstream heads seen while a plugin was held back
const PLUGINS_SEEN = "nvim/dot-plugins-seen.nuon"
const MASON_PACKAGES = "config/lua/lib/mason_packages.lua"
const MASON_REGISTRY = "https://github.com/mason-org/mason-registry"
# its release tags carry the day the registry's own release job cut them
const REGISTRY_PIN = 'packages\.registry = "(?<tag>\d{4}-\d{2}-\d{2}-[a-z-]+)"'
const DATE_LENGTH = 10

# fetches every plugin without moving it; one "dot-update <name> <from> <to> <dir> <url>" line per one behind upstream
const UPDATES_LUA = '
require("lazy").check({ wait = true, show = false })
for name, p in pairs(require("lazy.core.config").plugins) do
    local u = p._.updates
    if u then io.write("dot-update ", name, " ", u.from.commit, " ", u.to.commit, " ", p.dir, " ", p.url, "\n") end
end
'

def git-ancestor [dir: path, commit: string, of: string]: nothing -> bool {
    assert ($commit =~ $COMMIT) $"git-ancestor: ($commit) is not a full commit"
    assert ($of =~ $COMMIT) $"git-ancestor: ($of) is not a full commit"
    (^git -C $dir merge-base --is-ancestor $commit $of | complete).exit_code == 0
}

# Each update's pin: the newest head seen UPDATE_COOLDOWN ago that upstream's head still contains, else null.
def plugins-cooled [updates: table, seen: record, now: datetime]: nothing -> record<pins: record, seen: record> {
    assert equal ($updates.name | uniq) $updates.name "plugins-cooled: a plugin has two updates"
    let current = $updates | where from == $it.to
    assert ($current | is-empty) $"plugins-cooled: nothing to move for ($current.name)"
    let picked = $updates | each {|u|
        let known = $seen | get --optional $u.name | default []
        let known = if $u.to in $known.commit { $known } else { $known | append {commit: $u.to, seen: $now} }
        let ripe = $known | where {|k| $now - $k.seen >= $UPDATE_COOLDOWN and $k.commit != $u.from and (git-ancestor $u.dir $k.commit $u.to) }
        let pin = $ripe | last 1 | get --optional 0

        {name: $u.name, pin: $pin.commit?, seen: (if $pin == null { $known } else { $known | where seen > $pin.seen })}
    }

    let kept = $picked | where {|p| $p.pin != null and $p.pin in $p.seen.commit }
    assert ($kept | is-empty) $"plugins-cooled: a picked head would be picked again for ($kept.name)"
    {
        pins: ($picked | where pin != null | reduce --fold {} {|p, acc| $acc | insert $p.name $p.pin })
        seen: ($picked | where ($it.seen | is-not-empty) | reduce --fold {} {|p, acc| $acc | insert $p.name $p.seen })
    }
}

# Moves lazy-lock.json to the cooled heads and logs each move; restore then checks them out, no newer code ever is.
def plugins-cool []: nothing -> nothing {
    let run = ^env ...$QUIET_GIT nvim --headless ...$PREFETCH -c $"lua ($UPDATES_LUA)" +qa | complete
    # nvim exits 0 on a lua error (E5108): no update lines would then pass for every plugin being current
    if $run.exit_code != 0 or $run.stderr =~ 'E5108' { error make {msg: $"the plugin check failed: ($run.stderr | str trim)"} }
    let reported = $run.stdout | lines | where $it starts-with "dot-update "
    let updates = $reported | parse "dot-update {name} {from} {to} {dir} {url}"
    assert equal ($updates | length) ($reported | length) $"plugins-cool: UPDATES_LUA wrote lines that do not parse: ($reported)"
    let seen_file = xdg state $PLUGINS_SEEN
    let cooled = plugins-cooled $updates (open-or-empty $seen_file) (date now)
    let lock = open config/lazy-lock.json
    let moved = $updates | where name in ($cooled.pins | columns) and name in ($lock | columns)
    # upsert, not update: `update` here is this module's verb
    let lock_next = $moved | reduce --fold $lock {|u, acc|
        $acc | upsert $u.name ($acc | get $u.name | upsert commit ($cooled.pins | get $u.name))
    }
    assert equal ($lock_next | columns) ($lock | columns) "plugins-cool: the moved lock names other plugins"

    mkdir ($seen_file | path dirname)
    $cooled.seen | to nuon | save --force $seen_file

    for u in $moved { log-info $"nvim: ($u.name) ($u.url) ($u.from)..($cooled.pins | get $u.name)" }
    let held = $updates | where name not-in ($moved.name)
    if ($held | is-not-empty) { log-info $"nvim: held back under the ($UPDATE_COOLDOWN) cooldown: ($held.name | str join ' ')" }
    $lock_next | to json --indent 2 | save --force config/lazy-lock.json
}

# The newest registry release from a day a whole UPDATE_COOLDOWN back; only ever forward.
def registry-cool []: nothing -> nothing {
    assert ($UPDATE_COOLDOWN >= 1day) $"registry-cool: tags carry a day, and the cooldown is ($UPDATE_COOLDOWN)"
    let text = open --raw $MASON_PACKAGES
    let current = $text | parse --regex $REGISTRY_PIN | get 0.tag
    let cutoff = (date now) - $UPDATE_COOLDOWN | format date "%Y-%m-%d"
    let tags = ^git ls-remote --tags --refs $MASON_REGISTRY | lines | parse "{sha}\trefs/tags/{tag}" | get tag
    let newest = $tags | where $it =~ '^\d{4}-\d{2}-\d{2}-' and $it < $cutoff | sort | last
    if ($newest | str substring 0..<$DATE_LENGTH) <= ($current | str substring 0..<$DATE_LENGTH) { return }

    let moved = $text | str replace $'packages.registry = "($current)"' $'packages.registry = "($newest)"'
    | str replace --regex '(-- the mason-registry release .*?), \d{4}-\d{2}-\d{2};' $"$1, ($newest | str substring 0..<$DATE_LENGTH);"
    let pinned = $moved | parse --regex $REGISTRY_PIN | get tag
    assert equal $pinned [$newest] $"registry-cool: ($MASON_PACKAGES) would pin ($pinned)"

    log-info $"nvim: mason-registry ($current)..($newest)"
    $moved | save --force $MASON_PACKAGES
}

# moves the plugin pins (lazy-lock.json in the repo, committed by the sync) and the mason registry pin past their
# cooldown, then the mason tools to that registry's versions and the parsers
export def update [cfg: record]: nothing -> nothing {
    # unlinked, the check below finds no missing tool whatever the run did
    assert (config-linked) "update: nvim's config is not this module's"
    plugins-cool
    registry-cool
    # its progress stays back like nvim-run's; the pin and tool checks after it report a failure, with nvim's last lines
    let run = (^env ...$QUIET_GIT nvim --headless ...$PREFETCH "+Lazy! clean"
        "+lua require('lazy').install({ wait = true, show = false, lockfile = true })" "+Lazy! restore"
        +MasonUpdate +MasonToolsUpdateSync $"+lua require\('nvim-treesitter'\).update\(\):wait\(($TREESITTER_TIMEOUT_MS)\)"
        +qa) | complete

    let stale = plugins-stale
    let missing = tools-missing | where kind != unlisted

    if ($stale | is-not-empty) or ($missing | is-not-empty) {
        let tail = $"($run.stdout)\n($run.stderr)" | lines | where $it != "" | last 5 | str join "\n"
        let what = ($stale | each { $"plugin/($in)" }) ++ ($missing | each { $'($in.kind)/($in.name)' }) | str join ' '
        error make {msg: $"update left these behind: ($what)\n($tail)"}
    }
}
