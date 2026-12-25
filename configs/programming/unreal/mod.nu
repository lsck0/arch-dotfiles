use std/assert
use module.nu *
use ../../base/nftables/mod.nu [devtools-guard]
use ../../core/nas/scripts/vendor.nu [NAS_VENDOR_STAMP nas-vendor-dir nas-vendor-plan nas-vendor-set-aside]
use scripts/mcp-port.nu [MCP_PORT]

# volatile: a newer engine zip on the NAS is no local input
export const meta = {packages: {pacman: [libnotify shared-mime-info unzip]}, volatile: true}

const ZIP_GLOB = "Linux_Unreal_Engine_*.zip"
const EDITOR = "Engine/Binaries/Linux/UnrealEditor"
const ICON = "Engine/Source/Runtime/Launch/Resources/Linux/UnrealEngine.png"
const CANARY = '^[^\]\[*?]*/Private/[^\]\[*?/]+$'
const PLUGINS_INSTALL = path self scripts/unreal-install-plugins.nu
# the engine zip unpacks to ~60 GB
const INSTALL_TIMEOUT = 60min
const FREE_MIN_PERCENT = 15
const MCP_ADDRESS = $"127.0.0.1:($MCP_PORT)"
const MCP = {type: http, url: $"http://($MCP_ADDRESS)/mcp", gate: {probe: $MCP_ADDRESS, app: "the Unreal editor"}}

def engine-dir []: nothing -> path { xdg data unreal-engine }

def zip-version [name: string]: nothing -> string {
    assert (not ($name | str contains "/")) $"unreal: the version is read from a file's name, not from ($name)"
    $name | str replace --regex '\.zip$' '' | str replace 'Linux_Unreal_Engine_' ''
}

def desktop-text [version: string]: nothing -> string {
    assert ($version !~ '\n') $"unreal: the version ($version | to json) adds lines to the desktop entry"
    let icon = engine-dir | path join $ICON

    [
        "[Desktop Entry]" "Type=Application" "Name=Unreal Engine" $"Comment=Unreal Editor ($version)"
        "# the launcher (unreal-editor.nu) starts the mcp server"
        $"Exec=($nu.home-dir | path join .local bin unreal-editor) %U"
        (if ($icon | path exists) { $"Icon=($icon)" })
        "Terminal=false" "Categories=Development;IDE;" "MimeType=application/x-uproject;" "StartupWMClass=UnrealEditor"
    ] | compact | to text
}

# Drops the half-unpacked staging dir and exits 1.
def fail [staging: path, message: string]: nothing -> nothing {
    assert ($staging | str ends-with ".new") $"unreal: ($staging) is no staging dir to delete, after: ($message)"
    rm --recursive --force $staging
    print --stderr $"unreal: ($message)"
    exit 1
}

# Unpacks zip into a staging dir beside the engine and swaps it in once whole; never runs anything off the share.
export def unreal-install [zip: string]: nothing -> nothing {
    let name = $zip | path basename
    let engine = engine-dir
    # not /tmp: ~60 GB and /tmp is tmpfs; the old engine goes only once the new one is whole
    let staging = $"($engine).new"
    assert (not ($zip | str starts-with $engine)) $"unreal: ($zip) lies in a dir the install deletes"
    assert ($FREE_MIN_PERCENT in 1..99) $"unreal: ($FREE_MIN_PERCENT)% free is no bound"
    assert ($PLUGINS_INSTALL | path exists) $"unreal: no ($PLUGINS_INSTALL)"

    rm --recursive --force $staging
    mkdir $staging
    let totals = ^unzip -Zt $zip | complete
    let unpacked = $totals.stdout | parse --regex '(?<bytes>\d+) bytes uncompressed' | get --optional 0.bytes
    if $totals.exit_code != 0 or $unpacked == null { fail $staging $"cannot read ($name)" }
    let unpacked = $unpacked | into int
    let disk = ^df --output=avail,size --block-size=1 $staging | lines | last | str trim | split row --regex '\s+' | into int

    if $disk.0 - $unpacked < $disk.1 * $FREE_MIN_PERCENT // 100 {
        fail $staging $"($name) unpacks to ($unpacked | into filesize), which would leave less than ($FREE_MIN_PERCENT)% of the disk free"
    }

    # unzip fails only after tens of GB, and apparmor's deny-sensitive-home refuses every Private dir
    let canary = ^zipinfo -1 $zip | lines | where $it =~ $CANARY | get --optional 0

    if $canary != null {
        if (^unzip -q $zip $canary -d $staging | complete).exit_code != 0 {
            fail $staging $"cannot unpack ($canary) into ($staging), check the unzip apparmor profile"
        }

        rm --recursive --force $staging
        mkdir $staging
    }

    if (^unzip -q $zip -d $staging | complete).exit_code != 0 {
        fail $staging $"cannot unpack ($name) into ($staging)"
    }

    let root = [$staging] ++ (ls $staging | where type == dir | get name)
        | where {|d| ($d | path join Engine | path type) == dir } | get --optional 0

    if $root == null or not ($root | path join $EDITOR | path exists) {
        fail $staging $"no ($EDITOR) in ($name)"
    }

    $"($name)\n" | save --force ($root | path join $NAS_VENDOR_STAMP)
    nas-vendor-set-aside $engine
    rm --recursive --force $engine
    mv $root $engine
    rm --recursive --force $staging
    try { ^$PLUGINS_INSTALL } catch { print --stderr "unreal: plugins not installed, rerun unreal-install-plugins" }

    ^notify-send -a unreal "Unreal Engine installed" $"Version (zip-version $name) in ($engine)" | complete | ignore
}

export def link [cfg: record] {
    if $env.FORM_FACTOR? != "desktop" { return [] }
    let mime = xdg data mime
    let stamp = engine-dir | path join $NAS_VENDOR_STAMP
    let installed = file-trim $stamp
    let plan = nas-vendor-plan (nas-vendor-dir) $installed $ZIP_GLOB
    if $plan.note != null { log-note $"unreal: ($plan.note)" }
    (assert (open --raw scripts/unreal-editor.nu | str contains $'const EDITOR = "($EDITOR)"')
        $"unreal: the launcher starts another editor than ($EDITOR)")
    (assert (open --raw config/uproject.xml | str contains '"application/x-uproject"')
        "unreal: the desktop entry opens a type uproject.xml does not define")
    assert (not $plan.newer or $plan.zip != null) $"unreal: newer than ($installed), yet no zip"

    [
        (link-commands scripts/unreal-editor.nu scripts/unreal-install-plugins.nu)
        (file-copy config/uproject.xml ($mime | path join packages uproject.xml) --then [update-mime-database $mime])
        (mcp-servers {unreal-mcp: (if $installed != "" { $MCP })})
        (if $plan.newer { step unreal-install $plan.zip --key $plan.name --creates $stamp --timeout $INSTALL_TIMEOUT })
        # base/xdg refreshes the desktop database
        (if $installed != "" { file-text (xdg data applications unreal-engine.desktop) (desktop-text (zip-version $installed)) })
    ]
}

# the editor's mcp server runs whatever tool call reaches MCP_PORT: fw-devtools (base/nftables) keeps every uid but the
# owners off it
export def system [cfg: record] {
    assert ($MCP_PORT not-in [8000 8765]) $"unreal: port ($MCP_PORT) is vllm's or dot test's"
    if $env.FORM_FACTOR? == "desktop" { devtools-guard unreal $MCP_PORT }
}
