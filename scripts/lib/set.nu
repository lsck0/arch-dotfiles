# dot set: read, store and apply module options and platform keys; their schemas are options.nu and platform.nu.

const REPO = path self ../..
use log.nu *
use state.nu [SYSTEM_REPO save-atomic admin]
use system.nu [ENTRY]
use cli.nu [root-runner]
use options.nu [OPTION_ENABLE ROOT_OPTIONS_DIR options-schema option-target-parse option-store-check options-file-set]
use platform.nu [PLATFORM_TARGET platform-load platform-spec platform-rows platform-target platform-update]
use pipeline.nu [module-get pipeline-load pipeline-plan pipeline-apply]
use run.nu [link-run unlink-run system-part pending-exit pending-add]
use modules.nu [modules-discover]
use usage.nu [die]

def toggle-script [name: string]: nothing -> path {
    $REPO | path join scripts toggles $"toggle-($name).nu"
}

def option-runtime [spec: record]: nothing -> any {
    if ($spec.toggle? | default null) == null { return null }
    try { ^(toggle-script $spec.toggle) get | str trim } catch { null }
}

# --json marks fixed what dot set refuses here: options in root's file, the enable of a module the machine leaves off.
export def options-list [mod: any, json: bool]: nothing -> any {
    let ctx = pipeline-load $REPO user
    let mods = $ctx.modules | where {|m| $mod == null or $m.id == $mod }
    if $json {
        let writable = file-writable $ctx.platform.options_file
        let by_root = root-settable $ctx.platform.options_file
        let modules = $mods | each {|m|
            let raisable = enable-machine $ctx $m
            let options = options-schema $m | items {|key, spec|
                $spec | reject --optional toggle | merge {
                    key: $key
                    fixed: (($spec.scope == "machine" and not $writable and not $by_root) or ($key == $OPTION_ENABLE and not $raisable))
                    # set through root: the window lets go of the keyboard for its prompt
                    root: ($spec.scope == "machine" and not $writable and $by_root)
                    value: ($m.cfg | get $key)
                    source: ($m.sources | get $key)
                    runtime: (if $spec.apply == "live" { option-runtime $spec } else { null })
                }
            }
            {name: $m.id, label: $m.id, doc: ($m.meta.doc? | default ""), options: $options}
        }
        let platform = if $mod == null { {platform: (platform-list true)} } else { {} }
        return ({modules: $modules} | merge $platform | to json --raw)
    }
    $mods | each {|m| options-schema $m | items {|key, spec| {module: $m.id, option: $key, value: ($m.cfg | get $key), source: ($m.sources | get $key)} } }
    | flatten | where {|r| $mod != null or $r.option != $OPTION_ENABLE or not $r.value }
}

# Exits 2 on a target naming no module or option; called before a run opens, so a typo is never the last run.
export def option-target-check [target: string]: nothing -> nothing {
    if $target == $PLATFORM_TARGET { return }
    let cell = platform-target $target
    if $cell != null {
        if (platform-spec $cell) == null { die --misuse $"the platform has no key ($cell | str join '.'); dot set ($PLATFORM_TARGET) lists them" }
        return
    }
    let modules = modules-discover $REPO []
    if $target in $modules.id { return }
    let parts = option-target-parse $target
    let id = $parts.mod? | default $target
    let m = $modules | where id == $id | get --optional 0
    if $m == null { die --misuse $"no module ($id); dot plan --modules lists them" }
    if $parts.key not-in (options-schema $m | columns) {
        die --misuse $"($id) has no option ($parts.key); dot set ($id) lists them"
    }
}

# A checked target that is no module id, as its module and option.
export def option-target [target: string]: nothing -> record {
    option-target-parse $target
}

# Stores value at mod.key in the machine's or profile's options file; --default removes it so the layer below applies.
export def option-write [mod: string, key: string, value: any, machine: bool, --default]: nothing -> record {
    let ctx = pipeline-load $REPO user
    let m = module-get $ctx $mod
    let file = if $machine { $ctx.platform.options_file } else { $ctx.profile.options_file }
    let below = if $machine { $m.selected } else { enable-machine $ctx $m }
    let spec = option-store-check $m $key $value $default $below {name: (if $machine { "platform" } else { "profile" }), file: $file}
    if $spec.scope == "machine" and not $machine { error make {msg: $"($mod).($key) is a machine option, set it with dot set --machine ($mod).($key) <value>"} }
    let writable = file-writable $file
    if not $writable and not ($machine and (root-settable $file)) { error make {msg: (root-unsettable $file)} }
    if $writable {
        options-file-set $file [$mod $key] $value --remove=$default
    } else {
        root-set $"($mod).($key)" $value $default
    }
    # root's set ran the module's system part in the same entry
    let system_done = not $writable
    let resolved = pipeline-load $REPO user | get modules | where id == $mod | first
    {module: $m, spec: $spec, value: ($resolved.cfg | get $key), source: ($resolved.sources | get $key), machine: $machine, system_done: $system_done}
}

export def option-apply [target: string, set: record]: nothing -> nothing {
    mut results = []
    mut toggle_error = ""
    match $set.spec.apply {
        "live" => {
            if "apply" in $set.module.native {
                let ctx = pipeline-load $REPO user
                $results = pipeline-apply $ctx (pipeline-plan $ctx apply [$set.module.id] true) apply 1
            } else if ($set.spec.toggle? | default null) != null {
                let argv = match ($set.value | describe) { "bool" => [(if $set.value { "on" } else { "off" })], _ => [set ($set.value | into string)] }
                let toggled = ^(toggle-script $set.spec.toggle) ...$argv | complete
                if ($toggled.stdout | str trim | is-not-empty) { print ($toggled.stdout | str trim) }
                if $toggled.exit_code != 0 {
                    $toggle_error = $"toggle-($set.spec.toggle) exited ($toggled.exit_code): ($toggled.stderr | str trim | lines | last 1 | str join '')"
                }
            }
        }
        $apply => {
            if ($target | str ends-with $".($OPTION_ENABLE)") and $set.value == false and ($set.module.native | is-not-empty) {
                $results = unlink-run $set.module.id
                print $"note: ($set.module.id) unlinked; dot module remove ($set.module.id) also drops its packages"
            } else {
                # modules listing this one in meta.deps or meta.reads read its options through cfg.deps: they re-link with it
                let readers = pipeline-load $REPO user | get modules
                    | where {|m| $set.module.id in ($m.meta.deps ++ ($m.meta.reads? | default [])) and "link" in $m.verbs and $m.cfg.enable }
                    | get id
                let ids = (if "link" in $set.module.verbs { [$set.module.id] } else { [] }) ++ $readers
                if ($ids | is-not-empty) { $results = link-run $ids false }
            }
            if ($set.spec.scope == "machine" or $set.machine) and "system" in $set.module.verbs and (admin) and not ($set.system_done? | default false) {
                system-part $target
            }
            if $apply != "relink" {
                log-note $"($target) takes effect after a ($apply)"
            }
        }
    }
    let failed = $results | where not ok | each {|r| $"($r.id): ($r.error | default 'failed')" }
    let error = if ($failed | is-not-empty) { $"stored, the apply failed: ($failed | str join '; ')" } else if $toggle_error != "" { $"stored, ($toggle_error)" } else { null }
    if $error != null { error make {msg: $"($target): ($error)"} }
    pending-exit
}

# A module's enable below the profile: what the platform's groups select, unless its options turn it off.
def enable-machine [ctx: record, m: record]: nothing -> bool {
    $ctx.platform.options | get --optional $m.id | get --optional $OPTION_ENABLE | default $m.selected
}

# What dot set writes itself: a file in the checkout or the profile, never root's under /etc.
def file-writable [file: any]: nothing -> bool {
    $file != null and not ($file | str starts-with "/etc/")
}

# Root's own file an admin sets through root's set entry; never under DOT_SYSTEM=skip, so an agent stays out of root.
def root-settable [file: any]: nothing -> bool {
    ($file != null and ($file | str starts-with $ROOT_OPTIONS_DIR) and (root-store-allowed) and (admin)
        and (root-entry-sets) and (root-runner) != null)
}

# Whether this run may enter root to store a value: unset outside dot set, where DOT_SYSTEM alone decides.
def root-store-allowed []: nothing -> bool {
    match ($env.DOT_SET_ROOT_STORE? | default "") { "yes" => true, "no" => false, _ => ($env.DOT_SYSTEM? != "skip") }
}

# Why file, root's, is not settable from this process.
def root-unsettable [file: any]: nothing -> string {
    let where = $"this machine's settings are root's \(($file | default $ROOT_OPTIONS_DIR)\)"
    if $file == null or not ($file | str starts-with $ROOT_OPTIONS_DIR) { return $"($where), not settable from here" }
    if not (root-store-allowed) { return $"($where) and DOT_SYSTEM=skip keeps this run out of root" }
    if not (admin) { return $"($where): only an admin \(wheel\) sets them" }
    if not (root-entry-sets) { return $"($where): root's copy predates setting them, run dot apply once" }
    $"($where): no terminal or graphical session to ask for root from"
}

# Whether root's copy has the set entry yet; a copy from before it takes the next dot apply to learn it.
def root-entry-sets []: nothing -> bool {
    try { open --raw ($SYSTEM_REPO | path join $ENTRY) | str contains 'def "main set"' } catch { false }
}

# Stores target through root's copy (system-apply.nu set), behind sudo or pkexec's prompt.
def root-set [target: string, value: any, default: bool]: nothing -> nothing {
    let runner = root-runner
    let argv = [($SYSTEM_REPO | path join $ENTRY) set $target ($value | to json --raw)] ++ (if $default { [--default] } else { [] })
    let ran = ^$runner ...$argv | complete
    if $ran.exit_code != 0 {
        let why = $ran.stderr | str trim | lines | where $it != "" | last 1 | str join ""
        error make {msg: $"($target): root's set failed, storing it or running its system part \(($runner) exited ($ran.exit_code)\)(if $why != '' { ': ' + $why } else { '' })"}
    }
}

# The platform keys: key, value and source; --json adds spec and file; every key is fixed where the file is root's.
export def platform-list [json: bool]: nothing -> any {
    let platform = platform-load $REPO
    let writable = file-writable $platform.file
    let by_root = not $writable and (root-settable $platform.file)
    let rows = platform-rows $REPO $platform | each {|r|
        $r | merge {fixed: ($r.fixed or not ($writable or $by_root)), root: (not $r.fixed and $by_root), scope: machine}
    }
    if not $json { return ($rows | select key value source) }
    let label = if $platform.file == null { $PLATFORM_TARGET } else { $platform.file | path parse | get stem }
    {name: $PLATFORM_TARGET, label: $label, file: $platform.file, writable: $writable, options: $rows}
}

# Stores value (null: unset) at the platform key cell, validated like the whole file, only the key's lines rewritten.
export def platform-write [cell: list<string>, value: any]: nothing -> record {
    let target = $cell | prepend $PLATFORM_TARGET | str join "."
    let file = (platform-load $REPO).file
    let writable = file-writable $file
    if not $writable and not (root-settable $file) { error make {msg: (root-unsettable $file)} }
    let update = platform-update $REPO $file $cell $value
    if $update.updated != $update.text {
        if $writable { $update.updated | save-atomic $file } else { root-set $target $value ($value == null) }
    }
    let row = platform-rows $REPO (platform-load $REPO) | where key == ($cell | str join ".") | first
    {spec: $update.spec, value: $row.value, source: $row.source, changed: ($update.updated != $update.text)}
}

# A stored platform key's apply: an apply key pends until dot apply, a packages key until dot apply --packages.
export def --env platform-apply [target: string, set: record]: nothing -> nothing {
    if $set.changed {
        match $set.spec.apply {
            "apply" => {
                pending-add $target
                log-note $"($target): takes effect on the next dot apply"
            }
            "packages" => (log-note $"($target): takes effect on the next dot apply --packages")
            _ => {}
        }
    }
    pending-exit
}
