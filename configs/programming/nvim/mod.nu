use module.nu *
use ../../core/wallust/scripts/editor.nu [editor-roles]
use ../../core/wallust/scripts/font.nu [font-load]
use ../../core/wallust/scripts/palette.nu [palette-rgb rgb-to-hex]

const QUIET_GIT = [GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=advice.detachedHead GIT_CONFIG_VALUE_0=false]
# a cond that reads the terminal (image.nvim) holds in these runs, so their plugins are cloned and built here
const PREFETCH = [--cmd "lua vim.g.dot_prefetch = true"]

export const meta = {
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
    dictation_language: {
        type: string
        default: en
        doc: "Language <M-v> dictation transcribes, a whisper code such as en or de, or auto to detect it"
        label: "Dictation language"
        scope: user
    }
}
# lib/dot_options.lua reads it, its defaults when the file is absent
const OPTIONS_FILE = "dot-options.json"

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
    ^env ...$QUIET_GIT nvim --headless --cmd "lua vim.g.dot_probe = true" -c $"lua ($COND_LUA)" -c "qa" | lines
}

export def plugins-stale []: nothing -> list<string> {
    let pins = open config/lazy-lock.json
    # without lazy the probe loads no plugin spec, so none would count as enabled
    if not (xdg data nvim lazy lazy.nvim .git | path exists) { return ($pins | columns) }
    let enabled = plugins-enabled
    $pins | items {|name, pin|
        if $name not-in $enabled { return null }
        let git = xdg data nvim lazy $name .git
        if not ($git | path exists) or (head-commit $git) != $pin.commit { $name }
    } | compact
}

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
report("parser", require("lib.treesitter_parsers"), "/site/parser/%s.so")
-- installed but no longer listed: a package dropped from lib.mason_packages stays until removed
local listed = {}
for _, name in ipairs(require("lib.mason_packages")) do listed[name] = true end
for name, kind in vim.fs.dir(data .. "/mason/packages") do
    if kind == "directory" and not listed[name] then io.write("unlisted ", name, "\n") end
end
'

def config-linked []: nothing -> bool {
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
}

def install-commands [missing: table]: nothing -> list<string> {
    let kinds = $missing | get kind | uniq
    let unlisted = $missing | where kind == unlisted | get name
    [
        ...(if "parser" in $kinds { ["+TSInstallSync"] } else { [] })
        ...(if "mason" in $kinds { ["+MasonToolsInstallSync"] } else { [] })
        ...(if ($unlisted | is-empty) { [] } else { [$"+MasonUninstall ($unlisted | str join ' ')"] })
    ]
}

# a link, not copies: lazy writes lazy-lock.json and zg the spell word lists back into the config dir
export def link [cfg: record] {
    let restore = if (plugins-stale | is-not-empty) { ["+Lazy! restore"] } else { install-commands (tools-missing) }
    let config = xdg config nvim
    # before the first link the probes read no config, so only the step itself can tell what is missing
    let linked = config-linked
    let picked = $cfg | select spell_languages dictation_language
    let defaults = {spell_languages: $options.spell_languages.default, dictation_language: $options.dictation_language.default}
    let model = open $WHISPER_MODEL_PIN
    # molten writes a kernel's connection file there and never creates it; only a jupyter server run does
    let jupyter_runtime = xdg data jupyter runtime
    [
        (file-link config $config)
        (exec jupyter-runtime [mkdir -p -m 700 $jupyter_runtime] --creates $jupyter_runtime)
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
    ^env ...$QUIET_GIT nvim --headless ...$PREFETCH ...$commands "+qa" | complete | ignore
}

# Restore the plugins; nvim exits 0 even when every fetch failed, so the pins tell.
export def prefetch [...restore: string]: nothing -> nothing {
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
        error make {msg: $"($missing | length) tools are not installed after the restore \(:checkhealth nvim-treesitter\): ($names)(mason-errors ($missing | where kind == mason | get name))"}
    }
}

# Mason's own reason for each package it failed, the last of its log's lines naming it.
def mason-errors [names: list<string>]: nothing -> string {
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
        file-text (xdg cache $THEME_ROLES) $"($p | editor-roles $p.bg | insert ansi $ansi | to json --indent 2)\n" --generated
    }
    let font = file-text (xdg cache $THEME_FONT) $"(font-load | select mono size | to json)\n" --generated
    [$roles $font (step theme-push)] | compact
}

export def theme-push []: nothing -> nothing {
    let name = xdg cache $THEME_MARKER
    if not ($name | path exists) { return }
    let expr = $"luaeval\('require\(\"theme\"\).apply\(\"(open --raw $name | str trim)\"\)'\)"
    for server in (glob (xdg runtime "nvim.*")) {
        try { ^timeout ($THEME_PUSH_TIMEOUT / 1sec) nvim --server $server --remote-expr $expr o+e>| ignore }
    }
}

# moves the plugin pins (lazy-lock.json in the repo, committed by the sync) and the mason tools and parsers
export def update [cfg: record]: nothing -> nothing {
    # its progress stays back like nvim-run's; the pin and tool checks after it report a failure, with nvim's last lines
    let run = (^env ...$QUIET_GIT nvim --headless ...$PREFETCH "+Lazy! sync" +MasonUpdate +MasonToolsUpdateSync
        $"+lua require\('nvim-treesitter'\).update\(\):wait\(($TREESITTER_TIMEOUT_MS)\)" +qa) | complete
    let stale = plugins-stale
    let missing = tools-missing | where kind != unlisted
    if ($stale | is-not-empty) or ($missing | is-not-empty) {
        let tail = $"($run.stdout)\n($run.stderr)" | lines | where $it != "" | last 5 | str join "\n"
        let what = ($stale | each { $"plugin/($in)" }) ++ ($missing | each { $'($in.kind)/($in.name)' }) | str join ' '
        error make {msg: $"update left these behind: ($what)\n($tail)"}
    }
}
