use module.nu *
use ../../base/nftables/mod.nu [devtools-guard]
use ../../core/wallust/scripts/editor.nu [editor-roles]
use ../../core/wallust/scripts/palette.nu [palette-rgb]

export const meta = {packages: {pacman: [blender uv]}}

export const options = {mcp: $MCP_OPTION}

# the add-on runs any python the server sends, unsandboxed, so the bridge never auto-starts
const MCP_URL = "https://projects.blender.org/lab/blender_mcp.git"
# v1.0.3, 2026-09-11; bump with constraints.txt (uv pip freeze of the tool env)
const MCP_COMMIT = "2cea8d566dde07fbac28a61d698909d69724e853"
const MCP_PORT = 9876
const MCP_HOST = "127.0.0.1"
const MCP_PACKAGE = $"blender-mcp @ git+($MCP_URL)@($MCP_COMMIT)#subdirectory=mcp"
# apparmor keeps the venv read-only (no runtime __pycache__) and execs only a uv-managed python, never /usr/bin's; its
# minor pinned, else uv takes the newest it can fetch, so two installs a release apart run different pythons
const INSTALL_FLAGS = ["--compile-bytecode" "--managed-python" "--python" "3.13"]
const HERE = path self .
const CONSTRAINTS = $HERE | path join config constraints.txt
const PREFS_SCRIPT = $HERE | path join scripts mcp-prefs.py
const THEME_SCRIPT = $HERE | path join scripts theme.py
const OPENAL_NOISE = "[ALSOFT]"
# the comfy_generate extension: the Generate sidebar over llm/comfyui's comfy-gen
const GENERATE = "comfy_generate"
const GENERATE_ADDON = "bl_ext.user_default.comfy_generate"

def src []: nothing -> path { xdg cache blender-mcp src }

def addon-src []: nothing -> path { src | path join addon blender_mcp_addon }

def pin []: nothing -> string {
    $"($MCP_COMMIT) (open --raw $CONSTRAINTS | hash sha256) ($INSTALL_FLAGS | str join ' ')"
}

# blender keeps extensions and prefs per major.minor, so a new one starts without the add-ons
def user-version []: nothing -> string { package-version blender | default "" | split row "." | first 2 | str join "." }

# the prefs script writes MCP_HOST and MCP_PORT, so these four and the user dir's version are the whole input
def addon-pin []: nothing -> string {
    $"($MCP_COMMIT) (open --raw $PREFS_SCRIPT | hash sha256) ($MCP_HOST):($MCP_PORT) (user-version)"
}

# the extension's files and the user dir's version are the whole input
def generate-pin []: nothing -> string {
    glob ($HERE | path join config $GENERATE "*") | where ($it | path type) == file | sort | each { open --raw $in | hash sha256 }
    | append (user-version) | str join " "
}

export def link [cfg: record] {
    if (which blender uv | length) < 2 { return [] }
    [
        (fetch-git $MCP_URL $MCP_COMMIT (src))
        (exec server-install [uv tool install -q --force ...$INSTALL_FLAGS --constraints $CONSTRAINTS $MCP_PACKAGE]
            --network --key (pin) --undo [uv tool uninstall blender-mcp])
        # builds from the fetched tree: while the fetch is pending, so is the add-on
        (step addon-install --requires (addon-src) --key (addon-pin))
        (step generate-install --key (generate-pin))
        (link-commands scripts/blender-mcp-bridge.sh)
        (desktop-override blender.desktop {
            let entry = desktop-set {Actions: "mcp-bridge;"}
            let bridge = $nu.home-dir | path join .local bin blender-mcp-bridge
            $"($entry)\n[Desktop Action mcp-bridge]\nName=Blender with MCP bridge\nExec=($bridge) %f\n"
        })
        (if $cfg.mcp { mcp-servers {blender-mcp: {
            type: stdio, command: (^uv tool dir --bin | str trim | path expand | path join blender-mcp), args: []
            env: {BLENDER_MCP_HOST: $MCP_HOST, BLENDER_MCP_PORT: ($MCP_PORT | into string)}
            gate: {probe: $"($MCP_HOST):($MCP_PORT)", app: "Blender with its MCP bridge (blender-mcp-bridge)"}
        }} })
    ]
}

# the bridge execs whatever python reaches MCP_PORT: fw-devtools (base/nftables) keeps every uid but the owners off it
export def system [cfg: record] {
    devtools-guard blender $MCP_PORT
}

def blender-run [args: list<string>]: nothing -> nothing {
    let run = ^blender ...$args | complete
    # blender -c reports its errors on stdout, while stderr carries openal's complaints about a missing sound server
    let said = $"($run.stdout)\n($run.stderr)" | lines | where {|l| ($l | str trim | is-not-empty) and not ($l | str starts-with $OPENAL_NOISE) }
    if $run.exit_code != 0 { error make {msg: $"blender ($args | first 3 | str join ' ') exited ($run.exit_code): ($said | last 5 | str join "\n")"} }
}

# Builds an extension from its source tree and installs it into the user_default repository, unless the same tree is in.
def extension-install [source: path, id: string]: nothing -> nothing {
    let query = 'import bpy; print("EXT=" + bpy.utils.user_resource("EXTENSIONS"))'
    let probe = ^blender -b --factory-startup --python-expr $query | complete
    let extensions = $probe.stdout | lines | parse "EXT={dir}" | get --optional 0.dir

    if $extensions == null { error make {msg: "blender: no user extensions dir"} }
    let installed = $extensions | path join user_default $id
    if (^diff -rq -x __pycache__ -x '.*' $source $installed | complete).exit_code == 0 { return }

    tmp-dir-run {|tmp|
        let zip = $tmp | path join $"($id).zip"
        blender-run [-c extension build --source-dir $source --output-filepath $zip]
        blender-run [-c extension install-file -r user_default $zip]
    }
}

export def addon-install []: nothing -> nothing {
    extension-install (addon-src) mcp
    with-env {BLENDER_MCP_HOST: $MCP_HOST, BLENDER_MCP_PORT: ($MCP_PORT | into string)} {
        blender-run [-b --python-exit-code 1 --python $PREFS_SCRIPT]
    }
}

export def generate-install []: nothing -> nothing {
    extension-install ($HERE | path join config $GENERATE) $GENERATE

    let enable = (
        "import addon_utils, bpy\n"
        + $"addon_utils.enable\('($GENERATE_ADDON)', default_set=True, persistent=True\)\n"
        + $"assert addon_utils.check\('($GENERATE_ADDON)'\)[1], 'comfy_generate would not enable'\n"
        + "bpy.context.preferences.is_dirty = True\nbpy.ops.wm.save_userpref()\n"
    )

    blender-run [-b --python-exit-code 1 --python-expr $enable]
}

# The palette's theme, built from blender's stock one of its mode and saved into the preferences; read when blender
# starts. A blender left open saves its preferences on quit only once they were changed in it.
export def theme [cfg: record, wallpaper: string] {
    let p = palette-rgb blender
    if $p == null or not (command-exists blender) { return [] }

    let roles = $p | editor-roles $p.bg
    let palette = {light: $roles.light, bg: $roles.bg, fg: $roles.fg, accent: $roles.info, accent_text: $roles.accent_text}
    | to json --raw

    [(step theme-install $palette --key $"($palette) (open --raw $THEME_SCRIPT | hash sha256) (user-version)")]
}

export def theme-install [palette: string]: nothing -> nothing {
    with-env {BLENDER_THEME_PALETTE: $palette} { blender-run [-b --python-exit-code 1 --python $THEME_SCRIPT] }
}
