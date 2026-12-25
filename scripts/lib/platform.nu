# Machine facts, exported to modules as uppercase env vars (platform-has).

use std/assert
use state.nu [file-trim]
use options.nu [option-value-errors options-nuon-set ROOT_OPTIONS_DIR options-file-beside options-read nuon-files-without-options]

export const PLATFORM_NAME_FILE = $"($ROOT_OPTIONS_DIR)platform"
# a machine without a platform of its own (server, custom answers): its platform file and options, root's
export const PLATFORM_LOCAL_FILES = [$"($ROOT_OPTIONS_DIR)platform.nuon" $"($ROOT_OPTIONS_DIR)platform.options.nuon"]
# what dot set calls the platform file, its keys below it: platform.label, platform.facts.homelab
export const PLATFORM_TARGET = "platform"
# the checkout's own machine platform and its options (`dot set --machine`), git-ignored
export const PLATFORM_REPO_LOCAL = [platforms/local.nuon platforms/local.options.nuon]
const FORM_FACTORS = [desktop laptop server vm wsl]
# The facts a platform file may set, typed like module options; platform-env exports each as an uppercase env var.
export const PLATFORM_FACTS = {
    homelab: {type: bool, default: false, label: "Homelab", doc: "On the homelab: its DNS, mirror and services"}
    wireguard: {type: "string?", default: null, label: "WireGuard", doc: "The tunnel config in configs/secrets/keys, as wireguard/<name>.conf"}
    secure_boot_own_keys: {type: bool, default: false, label: "Own secure boot keys", doc: "Signs the boot chain with its own enrolled keys"}
    lsck0_snapshot: {type: "string?", default: null, pattern: '^\d{4}-\d{2}-\d{2}$',
        label: "lsck0 snapshot", doc: "Pins [lsck0] to a dated snapshot, YYYY-MM-DD"}
    offload: {type: "string?", default: null, choices: [target client],
        label: "Offload role", doc: "Runs offloaded jobs (target) or sends them (client)"}
}

# Every key of a platform file but facts, typed like module options. hostname names the platform and stays fixed.
const PLATFORM_KEYS = {
    hostname: {type: string, default: null, label: "Hostname", doc: "Set at install, /etc/hostname when unset", fixed: true}
    label: {type: "string?", default: null, label: "Label", doc: "The installer's menu entry", apply: live}
    form_factor: {type: "string?", default: null, choices: $FORM_FACTORS, label: "Form factor", doc: "Probed when unset", apply: apply}
    groups: {type: "list<string>", default: [], nonempty: true,
        label: "Groups", doc: "Groups or group/module; unset means all, never secrets", apply: apply}
    extra_packages: {type: "list<string>", default: [],
        label: "Extra packages", doc: "pacman packages beside the modules'", group: packages, apply: packages}
    packages_keep: {type: "list<string>", default: [],
        label: "Keep pacman", doc: "Installed by hand, never removed as undeclared", group: packages, apply: packages}
    flatpak_keep: {type: "list<string>", default: [],
        label: "Keep flatpak", doc: "Installed by hand, never removed as undeclared", group: packages, apply: packages}
    nix_keep: {type: "list<string>", default: [],
        label: "Keep nix", doc: "Installed by hand, never removed as undeclared", group: packages, apply: packages}
}
const PLATFORM_FACTS_KEY = "facts"
const PLATFORM_FACTS_GROUP = "facts"
const PLATFORM_FACTS_APPLY = "apply"
const PACKAGE_NAME = '^\S+$'
const GPU_VENDORS = {"0x1002": amd, "0x8086": intel, "0x10de": nvidia}
# a fact's name, as platform-env's env var and a cell path take it
const FACT_NAME = '^[a-z][a-z0-9_]*$'

# Every group under configs/ but secrets, which is on wherever the submodule is pulled.
export def platform-groups-all [repo: path]: nothing -> list<string> {
    assert ($repo | str starts-with "/") $"platform-groups-all: ($repo) depends on the working directory"
    ls ($repo | path join configs) | where type == dir | get name | path basename | where $it != secrets | sort
}

# Every named platform's file, the options files left out.
export def platform-files [repo: path]: nothing -> list<path> {
    let files = nuon-files-without-options ($repo | path join platforms)
    assert ($files | all {|f| (options-file-beside $f) != $f }) "platform-files: a platform that would hold its own options"
    $files
}

# A named platform's options file, {} for one without (vm).
export def platform-options-read [repo: path, name: string]: nothing -> record {
    assert ($name != "") "platform-options-read: a platform without a name"
    assert ($name !~ '/') $"platform-options-read: ($name) is a path, not a platform's name"
    options-read (options-file-beside ($repo | path join platforms $"($name).nuon"))
}

# The platform file in effect: root's local one, the checkout's local one, else the named one; null for none.
# A name with no platform file is an error, never a fallback to every group.
export def platform-file [repo: path]: nothing -> any {
    assert equal (options-file-beside $PLATFORM_LOCAL_FILES.0) $PLATFORM_LOCAL_FILES.1 "platform-file: root's platform loses its options"
    assert equal (options-file-beside $PLATFORM_REPO_LOCAL.0) $PLATFORM_REPO_LOCAL.1 "platform-file: the local platform loses its options"
    let name = file-trim $PLATFORM_NAME_FILE
    let named = if $name != "" { $repo | path join platforms $"($name).nuon" }

    let found = [$PLATFORM_LOCAL_FILES.0 ($repo | path join $PLATFORM_REPO_LOCAL.0) $named]
        | compact | where ($it | path exists) | get --optional 0

    if $found == null and $named != null {
        let known = platform-files $repo | each { path parse | get stem } | str join ', '
        error make {msg: ($"($PLATFORM_NAME_FILE) names '($name)', but there is no ($named) \(platforms: ($known)\); "
            + $"fix it with: echo <platform> | sudo tee ($PLATFORM_NAME_FILE)")}
    }

    assert ($found == null or ($found | str starts-with "/")) $"platform-file: ($found) depends on the working directory"
    $found
}

def platform-probe-form-factor []: nothing -> string {
    let virt = try { ^systemd-detect-virt | str trim } catch { "none" }
    if $virt == "wsl" { return "wsl" }
    if $virt != "none" { return "vm" }
    let probed = if (glob /sys/class/power_supply/BAT* | is-not-empty) { "laptop" } else { "desktop" }
    assert ($probed in $FORM_FACTORS) $"platform-probe-form-factor: no form factor '($probed)'"
    $probed
}

# The spec of a platform key as a cell path below the file's record, null for none; label, group and apply filled.
export def platform-spec [cell: list<string>]: nothing -> any {
    assert ($cell | is-not-empty) "platform-spec: no key asked for"
    let spec = if ($cell | length) == 2 and $cell.0 == $PLATFORM_FACTS_KEY {
        $PLATFORM_FACTS | get --optional $cell.1 | if $in != null { merge {group: $PLATFORM_FACTS_GROUP, apply: $PLATFORM_FACTS_APPLY} }
    } else if ($cell | length) == 1 and $cell.0 != $PLATFORM_FACTS_KEY {
        $PLATFORM_KEYS | get --optional $cell.0
    }

    if $spec == null { return null }
    let filled = {group: "", fixed: false, apply: live} | merge $spec
    assert ($filled.type != "") $"platform-spec: ($cell | str join '.') has no type"
    assert ("doc" in $filled) $"platform-spec: the settings window has no text for ($cell | str join '.')"
    assert ($filled.apply in [live apply packages]) $"platform-spec: ($cell | str join '.') is applied by '($filled.apply)'"
    $filled
}

# The cell path below the platform file a target names, null for a target that is no platform key.
export def platform-target [target: string]: nothing -> any {
    let prefix = $"($PLATFORM_TARGET)."
    if not ($target | str starts-with $prefix) { return null }
    let cell = $target | str substring ($prefix | str length).. | split row "."
    assert equal ($cell | prepend $PLATFORM_TARGET | str join ".") $target "platform-target: the cell names another target"
    $cell
}

# The platform file's text before and after value (null: unset) lands at cell, validated like the whole file.
export def platform-update [repo: path, file: path, cell: list<string>, value: any]: nothing -> record {
    assert ($file | str starts-with "/") $"platform-update: ($file) depends on the working directory"
    let target = $cell | prepend $PLATFORM_TARGET | str join "."
    let spec = platform-spec $cell

    if $spec == null { error make {msg: $"the platform has no key ($cell | str join '.'); dot set ($PLATFORM_TARGET) lists them"} }
    if $spec.fixed { error make {msg: $"($target) names the platform, it is set at install"} }
    let bad = if $value == null { [] } else { platform-value-errors $repo $cell $value "dot set" }
    if ($bad | is-not-empty) { error make {msg: ($bad | str join "\n")} }
    let text = open --raw $file
    let updated = $text | options-nuon-set $cell $value --remove=($value == null)
    let errors = platform-errors $repo ($updated | from nuon) $file

    if ($errors | is-not-empty) { error make {msg: ($errors | str join "\n")} }
    let stored = $updated | from nuon | get --optional ($cell | into cell-path)
    assert ($stored == $value) $"platform-update: ($target) reads back as ($stored | to nuon), not ($value | to nuon)"
    assert ($updated | str ends-with "\n") $"platform-update: ($file) would end without a newline"

    {spec: $spec, text: $text, updated: $updated}
}

# Every platform key's cell path, the file's order, the facts last.
export def platform-cells []: nothing -> list<list<string>> {
    assert ($PLATFORM_FACTS_KEY not-in $PLATFORM_KEYS) $"platform-cells: ($PLATFORM_FACTS_KEY) is a key of its own too"
    assert ($PLATFORM_FACTS | columns | all { $in =~ $FACT_NAME }) "platform-cells: a fact no env var can name"
    ($PLATFORM_KEYS | columns | each { [$in] }) ++ ($PLATFORM_FACTS | columns | each { [$PLATFORM_FACTS_KEY $in] })
}

# Why raw (a platform file's record) is no valid platform, each line naming file; empty when it is.
export def platform-errors [repo: path, raw: record, file: string]: nothing -> list<string> {
    assert ($file != "") "platform-errors: errors that name no file"
    let known = ($PLATFORM_KEYS | columns) ++ [$PLATFORM_FACTS_KEY]
    let unknown = $raw | columns | where $it not-in $known

    if ($unknown | is-not-empty) { return [$"($file): unknown keys ($unknown | str join ', '), known: ($known | str join ', ')"] }
    let facts = $raw | get --optional $PLATFORM_FACTS_KEY | default {}
    if not ($facts | describe | str starts-with record) { return [$"($file): facts is ($facts | describe), wants a record"] }
    let unknown_facts = $facts | columns | where $it not-in $PLATFORM_FACTS

    if ($unknown_facts | is-not-empty) {
        return [$"($file): unknown facts ($unknown_facts | str join ', '); a per-module setting is a module option"]
    }

    let keys = $raw | reject --optional $PLATFORM_FACTS_KEY | items {|key, value| platform-value-errors $repo [$key] $value $file } | flatten
    let typed = $facts | items {|fact, value| platform-value-errors $repo [$PLATFORM_FACTS_KEY $fact] $value $file } | flatten

    $keys ++ $typed
}

# Why value does not fit the platform key at cell: its type, choices and pattern, a list's entries, the groups' existence.
export def platform-value-errors [repo: path, cell: list<string>, value: any, file: string]: nothing -> list<string> {
    let spec = platform-spec $cell
    assert ($spec != null) $"platform-value-errors: no key ($cell | str join '.')"
    let id = $cell | drop | prepend $PLATFORM_TARGET | str join "."
    let name = $cell | last
    let typed = option-value-errors $id $name $spec $value $file

    if ($typed | is-not-empty) or not ($spec.type | str starts-with "list<") { return $typed }
    assert (($value | describe) =~ '^(list|table)') $"platform-value-errors: ($cell | str join '.') is ($value | describe) and passed as a list"
    let where = $"($file): ($id).($name)"
    let malformed = $value | where {|v| ($v | describe) != "string" or not ($v =~ $PACKAGE_NAME) }

    if ($malformed | is-not-empty) { return [$"($where): ($malformed | to nuon) are no names"] }

    if ($spec.nonempty? | default false) and ($value | is-empty) {
        return [$"($where): empty, unset it with dot set --default ($id).($name) instead"]
    }

    if $cell != [groups] { return [] }
    let all = platform-groups-all $repo
    let bad = $value | where {|g| $g not-in $all and not ($repo | path join configs $g mod.nu | path exists) }

    if ($bad | is-not-empty) { [$"($where): ($bad | str join ', ') not a group or module in configs/"] } else { [] }
}

# The validated platform; no groups means all, form_factor falls back to FORM_FACTOR, then a probe.
export def platform-load [repo: path]: nothing -> record {
    let file = platform-file $repo
    let raw = if $file == null { {} } else { open $file }
    let errors = platform-errors $repo $raw ($file | default "platform")

    if ($errors | is-not-empty) { error make {msg: ($errors | str join "\n")} }
    let all = platform-groups-all $repo
    let groups = $raw.groups? | default --empty $all

    let form_factor = $env.FORM_FACTOR? | default ($raw.form_factor? | default "")
        | default --empty { platform-probe-form-factor }

    let source = if ($env.FORM_FACTOR? | is-not-empty) { "FORM_FACTOR" } else { $file | default "platform" }
    if $form_factor not-in $FORM_FACTORS {
        error make {msg: $"($source): form_factor '($form_factor)' is not one of ($FORM_FACTORS | str join ', ')"}
    }
    let facts = $raw | get --optional $PLATFORM_FACTS_KEY | default {}
    assert ($facts | columns | all { $in in $PLATFORM_FACTS }) $"platform-load: platform-errors passed an unknown fact in ($facts | to nuon)"
    let options_file = if $file != null { options-file-beside $file }
    assert ($groups | is-not-empty) $"platform-load: ($repo) has no group at all, every module would read as retired"
    assert ("form_factor" not-in $PLATFORM_FACTS) "platform-load: a declared fact form_factor would be overwritten"
    assert (($options_file == null) == ($file == null)) $"platform-load: ($file) with the options of ($options_file)"

    {
        file: $file
        hostname: ($raw.hostname? | default { open --raw /etc/hostname | str trim })
        form_factor: $form_factor
        groups: $groups
        extra_packages: ($raw.extra_packages? | default [])
        facts: ($PLATFORM_FACTS | columns | each {|name| [$name ($facts | get --optional $name)] } | into record | upsert form_factor $form_factor)
        packages_keep: ($raw.packages_keep? | default [])
        flatpak_keep: ($raw.flatpak_keep? | default [])
        nix_keep: ($raw.nix_keep? | default [])
        options_file: $options_file
        options: (if $options_file == null { {} } else { options-read $options_file })
    }
}

# Each platform key as the settings window shows it: spec, value in effect and source (platform or default).
export def platform-rows [repo: path, platform: record]: nothing -> table {
    let raw = if $platform.file == null { {} } else { open $platform.file }
    assert (($raw | describe) =~ '^record') $"platform-rows: ($platform.file) is no record, platform-load let it through"

    let rows = platform-cells | each {|cell|
        let spec = platform-spec $cell
        let set = $raw | get --optional ($cell | into cell-path)

        let fallback = match $cell {
            [hostname] => (open --raw /etc/hostname | str trim)
            [form_factor] => ($env.FORM_FACTOR? | default --empty (platform-probe-form-factor))
            [groups] => (platform-groups-all $repo)
            _ => $spec.default
        }

        let choices = if $cell == [groups] { $fallback ++ ($set | default [] | where $it not-in $fallback) } else { $spec.choices? }

        $spec | merge {
            key: ($cell | str join ".")
            default: $fallback
            value: ($set | default $fallback)
            source: (if $set == null { "default" } else { "platform" })
        } | merge (if $choices == null { {} } else { {choices: $choices} })
    }

    assert (($rows.key | uniq | length) == ($rows | length)) $"platform-rows: a key twice in ($rows.key | str join ' ')"
    $rows
}

# The facts as uppercase env vars: true is "1", false and null empty.
export def platform-env [platform: record]: nothing -> record {
    let vars = $platform.facts | items {|name, value|
        assert ($name =~ $FACT_NAME) $"platform-env: no env var for the fact '($name)'"

        let text = match ($value | describe) {
            "bool" => (if $value { "1" } else { "" })
            "nothing" => ""
            _ => ($value | into string)
        }

        {name: ($name | str uppercase), value: $text}
    } | transpose -r -d

    assert (($vars | columns | length) == ($platform.facts | columns | length)) "platform-env: two facts of one env var"
    $vars
}

# Whether the fact's env var from platform-env is set.
export def platform-has [fact: string]: nothing -> bool {
    assert ($fact =~ $FACT_NAME) $"platform-has: '($fact)' is no fact's name"
    # a misspelt fact would read as unset for good
    assert ($fact in $PLATFORM_FACTS or $fact == "form_factor") $"platform-has: no fact ($fact)"
    $env | get --optional ($fact | str uppercase) | default "" | is-not-empty
}

# GDK_SCALE for X11 apps under force_zero_scaling: 1 on a laptop, else 2.
export def display-xwayland-scale [form_factor: string]: nothing -> int {
    assert ($form_factor in $FORM_FACTORS) $"display-xwayland-scale: no form factor '($form_factor)'"
    if $form_factor == "laptop" { 1 } else { 2 }
}

# A laptop's built-in panel by output name.
export const INTERNAL_PANEL = '^(eDP|LVDS|DSI)-'

# The main output of a monitors list: the internal panel, else the largest, the first on a tie; null for none.
export def monitors-main [monitors: list<record>]: nothing -> any {
    let internal = $monitors | where output =~ $INTERNAL_PANEL
    if ($internal | is-not-empty) { return $internal.0.output }

    let sized = $monitors | each {|m|
        let size = $m.mode | parse --regex '(?<w>\d+)x(?<h>\d+)' | into int w h | get --optional 0 | default {w: 0, h: 0}
        {output: $m.output, area: ($size.w * $size.h)}
    }

    if ($sized | is-empty) { return null }

    let main = $sized | where area == ($sized.area | math max) | first | get output
    assert ($main !~ $INTERNAL_PANEL) $"monitors-main: ($main) is internal and was passed over"
    $main
}

# GDK_SCALE a monitors list implies: the main output's scale rounded, at least 1, else the form factor's.
export def monitors-xwayland-scale [monitors: list<record>, main: any, form_factor: string]: nothing -> int {
    let scale = $monitors | where output == $main | get --optional 0.scale
    if ($scale | describe) not-in [int float] { return (display-xwayland-scale $form_factor) }
    [1 ($scale | math round | into int)] | math max
}

# Vram by pci address from nvidia-smi, as the proprietary driver puts none in sysfs; empty without it.
def nvidia-vram []: nothing -> record {
    if not ("/proc/driver/nvidia/version" | path exists) or (which nvidia-smi | is-empty) { return {} }
    let run = do { ^timeout 5 nvidia-smi --query-gpu=pci.bus_id,memory.total --format=csv,noheader,nounits } | complete
    if $run.exit_code != 0 { return {} }

    # its bus id carries an 8-digit domain where sysfs has 4
    let vram = $run.stdout | lines | parse --regex '^0*(?<bus>[0-9A-Fa-f]{4}:[0-9A-Fa-f]{2}:[0-9A-Fa-f]{2}\.[0-9]), *(?<mib>\d+)'
        | reduce --fold {} {|r, acc| $acc | insert ($r.bus | str lowercase) (($r.mib | into int) * 1MiB) }

    assert ($vram | columns | all { $in == ($in | str lowercase) }) $"nvidia-vram: sysfs has no such address in ($vram | to nuon)"
    $vram
}

# The DRM cards, best first: most vram, then the one the firmware booted on.
export def gpu-list []: nothing -> table {
    let nvidia = nvidia-vram

    let cards = glob /sys/class/drm/card[0-9]* | where ($it | path basename) =~ '^card\d+$' | each {|card|
        let dev = $card | path join device
        let read = {|f| file-trim ($dev | path join $f) }
        let pci = ^readlink -f $dev | path basename
        let render = ls ($dev | path join drm) | get name | path basename | where ($it | str starts-with renderD) | get --optional 0

        {
            index: ($card | path basename | str replace card "" | into int)
            vendor: ($GPU_VENDORS | get --optional (do $read vendor) | default other)
            vram: (do $read mem_info_vram_total | if ($in | is-empty) { $nvidia | get --optional $pci | default 0 } else { into int } | into filesize)
            boot_vga: ((do $read boot_vga) == "1")
            render: (if $render == null { null } else { $"/dev/dri/($render)" })
            by_path: $"/dev/dri/by-path/pci-($pci)-render"
        }
    } | sort-by vram boot_vga --reverse

    let indexes = $cards | each { $in.index }
    assert (($indexes | uniq | length) == ($cards | length)) $"gpu-list: a card twice in ($indexes | to nuon)"
    $cards
}

# Hyprland's monitors without an agent's headless outputs; --all keeps disabled ones. Empty outside Hyprland.
export def monitors-live [--all]: nothing -> table {
    if (which hyprctl | is-empty) { return [] }
    try { ^hyprctl -j monitors ...(if $all { [all] } else { [] }) | from json } catch { [] } | where name !~ '^HEADLESS-'
}
