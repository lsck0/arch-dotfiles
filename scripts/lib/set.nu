# dot set: read, store and apply module options and platform keys; their schemas are options.nu and platform.nu.

const REPO = path self ../..
use log.nu *
use state.nu [SYSTEM_REPO save-atomic admin flag]
use system.nu [ENTRY]
use cli.nu [root-runner]
use options.nu [OPTION_ENABLE ROOT_OPTIONS_DIR options-schema option-target-parse option-store-check options-file-set]
use platform.nu [PLATFORM_TARGET platform-load platform-spec platform-rows platform-target platform-update]
use pipeline.nu [module-get pipeline-load pipeline-plan pipeline-apply]
use run.nu [link-run unlink-run system-part pending-exit pending-add root-prompt-accepted entry-declined]
use modules.nu [modules-discover]
use usage.nu [die]
use std/assert

# --json marks fixed what dot set refuses here: options in root's file, the enable of a module the machine leaves off.
export def options-list [mod: any, json: bool]: nothing -> any {
    let ctx = pipeline-load $REPO user --only (if $mod == null { null } else { [$mod] })
    let mods = $ctx.modules | where {|m| $mod == null or $m.id == $mod }
    assert ($mod == null or ($mods | length) == 1) $"options-list: ($mods | length) modules named ($mod)"

    if $json {
        let writable = file-writable $ctx.platform.options_file
        let by_root = root-settable $ctx.platform.options_file
        assert (not ($writable and $by_root)) $"options-list: ($ctx.platform.options_file) is both mine and root's"

        let layers = [{name: platform, values: $ctx.platform.options}] ++ (if $ctx.profile == null { [] } else {
            [{name: profile, values: $ctx.profile.options}]
        })

        let modules = $mods | each {|m|
            let raisable = enable-machine $ctx $m

            let options = options-schema $m | items {|key, spec|
                $spec | merge {
                    key: $key
                    fixed: (($spec.scope == "machine" and not $writable and not $by_root) or ($key == $OPTION_ENABLE and not $raisable))
                    # set through root: the window lets go of the keyboard for its prompt
                    root: ($spec.scope == "machine" and not $writable and $by_root)
                    value: ($m.cfg | get $key)
                    source: ($m.sources | get $key)
                    # every layer holding a value, the window's reset and its move between this machine and everywhere
                    layers: ($layers | where {|l| $key in ($l.values | get --optional $m.id | default {} | columns) } | get name)
                }
            }

            {name: $m.id, label: $m.id, doc: (module-doc $m), options: $options}
        }

        let platform = if $mod == null { {platform: (platform-list true)} } else { {} }
        # where a user option set for this machine goes: the platform's options file, root's, or nowhere
        let machine_store = if $writable { "file" } else if $by_root { "root" } else { "none" }
        return ({modules: $modules, machine_store: $machine_store} | merge $platform | to json --raw)
    }

    $mods | each {|m| options-schema $m | items {|key, spec|
        {module: $m.id, option: $key, value: ($m.cfg | get $key), source: ($m.sources | get $key)}
    } }
    | flatten | where {|r| $mod != null or $r.option != $OPTION_ENABLE or not $r.value }
}

# A module's one line: meta.doc, else the first sentence of its README, links and code marks dropped.
def module-doc [m: record]: nothing -> string {
    let doc = $m.meta.doc? | default ""
    let readme = $m.dir | path join README.md
    if $doc != "" or not ($readme | path exists) { return $doc }

    let paragraph = open --raw $readme | lines | skip until {|l| $l != "" and not ($l | str starts-with "#") }
        | take until {|l| $l == "" } | str join " "

    $paragraph | str replace --all --regex '\[([^\]]*)\]\([^)]*\)' '$1' | str replace --all '`' ''
        | parse --regex '^(?<sentence>.*?\.)(\s|$)' | get --optional 0.sentence | default $paragraph
}

# The spec of the option or platform key target names, null for a whole module or the platform; exits 2 on a target
# naming no module or option. Called before a run opens, so a typo is never the last run.
export def option-target-check [target: string]: nothing -> any {
    if $target == $PLATFORM_TARGET { return null }
    let cell = platform-target $target

    if $cell != null {
        let spec = platform-spec $cell
        if $spec == null { die --misuse $"the platform has no key ($cell | str join '.'); dot set ($PLATFORM_TARGET) lists them" }
        return $spec
    }

    let modules = modules-discover $REPO []
    if $target in $modules.id { return null }
    let parts = option-target-parse $target
    let id = $parts.mod? | default $target
    let m = $modules | where id == $id | get --optional 0

    if $m == null { die --misuse $"no module ($id); dot plan --modules lists them" }
    assert ($parts != null) $"option-target-check: ($id) is a module and was not listed as one"

    let spec = options-schema $m | get --optional $parts.key
    if $spec == null { die --misuse $"($id) has no option ($parts.key); dot set ($id) lists them" }
    $spec
}

# Stores value at mod.key in the machine's or profile's options file; --default removes it so the layer below applies.
export def --env option-write [mod: string, key: string, value: any, machine: bool, --default]: nothing -> record {
    assert (not $default or $value == null) $"option-write: ($mod).($key) reset and set to ($value | to nuon) at once"
    # the module's own detect is all a store reads; every module stays in the context, the rest undetected
    let ctx = pipeline-load $REPO user --only [$mod]
    let m = module-get $ctx $mod
    assert ($m.id == $mod) $"option-write: ($m.id) loaded for ($mod)"
    let file = if $machine { $ctx.platform.options_file } else { $ctx.profile.options_file }
    let below = if $machine { $m.selected } else { enable-machine $ctx $m }
    let spec = option-store-check $m $key $value $default $below {name: (if $machine { "platform" } else { "profile" }), file: $file}

    if $spec.scope == "machine" and not $machine {
        error make {msg: $"($mod).($key) is a machine option, set it with dot set --machine ($mod).($key) <value>"}
    }
    let writable = file-writable $file
    if not $writable and not ($machine and (root-settable $file)) { error make {msg: (root-unsettable $file)} }

    if $writable {
        options-file-set $file [$mod $key] $value --remove=$default
    } else {
        root-set $"($mod).($key)" $value $default
    }

    let after = pipeline-load $REPO user --only [$mod]
    let resolved = module-get $after $mod
    let layer = if $machine { $after.platform } else { $after.profile }
    let source = $resolved.sources | get $key
    if $machine and not $default and $source == "profile" {
        log-warn ($"($mod).($key): stored for the machine, but the profile's value in ($after.profile.options_file) wins here; "
            + $"drop that with: dot set --default ($mod).($key)")
    }

    if $key == $OPTION_ENABLE and not $resolved.cfg.enable {
        let dependents = $after.modules | where {|d| $d.cfg.enable and $mod in $d.meta.deps } | get id
        if ($dependents | is-not-empty) { log-warn $"($mod) is off, still on and depending on it: ($dependents | str join ', ')" }
    }

    let stored = $layer.options | get --optional $mod | get --optional $key
    assert ($stored == $value) $"option-write: ($mod).($key) reads back as ($stored | to nuon), not ($value | to nuon)"

    # modules listing this one in meta.deps or meta.reads read its options through cfg.deps: they re-link with it, a
    # theme-only one too, since link-run themes the modules it is named
    let readers = $after.modules
        | where {|r| $mod in ($r.meta.deps ++ ($r.meta.reads? | default [])) and ("link" in $r.verbs or "theme" in $r.verbs) and $r.cfg.enable }
        | get id

    assert ($mod not-in $readers) $"option-write: ($mod) reads its own options through cfg.deps"
    {
        module: $m, spec: $spec, value: ($resolved.cfg | get $key), source: $source, machine: $machine
        # root's set ran the module's system part in the same entry
        system_done: (not $writable), readers: $readers
    }
}

# Applies a stored option as its spec's apply says: live through the apply verb, else a relink (enable false unlinks).
export def option-apply [target: string, set: record]: nothing -> nothing {
    assert ($set.spec.apply in [live relink relogin reboot]) $"option-apply: ($target) is applied by '($set.spec.apply)'"
    assert ($target | str starts-with $"($set.module.id).") $"option-apply: ($target) is no option of ($set.module.id)"
    mut results = []

    match $set.spec.apply {
        "live" => {
            if "apply" in $set.module.native {
                let ctx = pipeline-load $REPO user
                $results = pipeline-apply $ctx (pipeline-plan $ctx apply [$set.module.id] true) apply 1
            }
        }
        $apply => {
            if ($target | str ends-with $".($OPTION_ENABLE)") and $set.value == false and ($set.module.native | is-not-empty) {
                $results = unlink-run $set.module.id
                print $"note: ($set.module.id) unlinked; dot module remove --machine ($set.module.id) also offers its packages for removal"
            } else {
                let relinked = "link" in $set.module.verbs or "theme" in $set.module.verbs
                let ids = (if $relinked { [$set.module.id] } else { [] }) ++ $set.readers
                if ($ids | is-not-empty) { $results = link-run $ids false }
            }

            let machine_wide = $set.spec.scope == "machine" or $set.machine

            if $machine_wide and "system" in $set.module.verbs and (admin) and not ($set.system_done? | default false) {
                system-part $target
            }

            if $apply != "relink" {
                log-note $"($target) takes effect after a ($apply)"
            }
        }
    }

    let failed = $results | where not ok | each {|r| $"($r.id): ($r.error | default 'failed')" }
    if ($failed | is-not-empty) { error make {msg: $"($target): stored, the apply failed: ($failed | str join '; ')"} }
    pending-exit
}

# A module's enable below the profile: what the platform's groups select, unless its options turn it off.
def enable-machine [ctx: record, m: record]: nothing -> bool {
    let enabled = $ctx.platform.options | get --optional $m.id | get --optional $OPTION_ENABLE | default $m.selected
    assert (($enabled | describe) == "bool") $"enable-machine: ($m.id) is enabled '($enabled)'"
    $enabled
}

# What dot set writes itself: a file in the checkout or the profile, never root's under /etc.
def file-writable [file: any]: nothing -> bool {
    assert ($file == null or ($file | str starts-with "/")) $"file-writable: ($file) depends on the working directory"
    $file != null and not ($file | str starts-with "/etc/")
}

# Root's own file an admin sets through root's set entry; never under DOT_SYSTEM=skip, so an agent stays out of root.
def root-settable [file: any]: nothing -> bool {
    assert (not (file-writable $ROOT_OPTIONS_DIR)) $"root-settable: ($ROOT_OPTIONS_DIR) would be written without root"
    $file != null and ($file | str starts-with $ROOT_OPTIONS_DIR) and (root-store-allowed) and (admin) and (root-runner) != null
}

# Whether this run may enter root to store a value: unset outside dot set, where DOT_SYSTEM alone decides.
def root-store-allowed []: nothing -> bool {
    assert ($env.DOT_SET_ROOT_STORE? in [null "" yes no]) $"root-store-allowed: DOT_SET_ROOT_STORE is '($env.DOT_SET_ROOT_STORE?)'"
    match ($env.DOT_SET_ROOT_STORE? | default "") { "yes" => true, "no" => false, _ => ($env.DOT_SYSTEM? != "skip") }
}

# Why file, root's, is not settable from this process.
def root-unsettable [file: any]: nothing -> string {
    assert (not (file-writable $file)) $"root-unsettable: ($file) needs no root"
    let where = $"this machine's settings are root's \(($file | default $ROOT_OPTIONS_DIR)\)"
    if $file == null or not ($file | str starts-with $ROOT_OPTIONS_DIR) { return $"($where), not settable from here" }
    if not (root-store-allowed) { return $"($where) and DOT_SYSTEM=skip keeps this run out of root" }
    if not (admin) { return $"($where): only an admin \(wheel\) sets them" }

    $"($where): no terminal or graphical session to ask for root from"
}

# Stores target through root's copy (system-apply.nu set), behind sudo or pkexec's prompt.
def root-set [target: string, value: any, default: bool]: nothing -> nothing {
    let runner = root-runner
    assert ($runner != null) $"root-set: no way to root for ($target), root-settable let it through"
    assert ($target != "") "root-set: no target to store"
    assert (not $default or $value == null) $"root-set: ($target) reset and set to ($value | to nuon) at once"
    let declined = $"($target): not stored, the ($runner) prompt was dismissed or refused"
    if not (root-prompt-accepted $runner) { error make {msg: $declined} }
    let argv = [($SYSTEM_REPO | path join $ENTRY) set $target] ++ (flag default $default)
    # the value goes on stdin: nu refuses a bare true, false, null or -5 in argv before root's main runs
    let ran = $value | to json --raw | ^$runner ...$argv | complete
    if (entry-declined {code: $ran.exit_code, stages: []} $runner) { error make {msg: $declined} }

    if $ran.exit_code != 0 {
        let why = $ran.stderr | str trim | lines | where $it != "" | last 1 | str join ""
        let detail = if $why == "" { "" } else { $": ($why)" }
        let ran_as = $"($runner) exited ($ran.exit_code)"
        error make {msg: $"($target): root's set failed, storing it or running its system part \(($ran_as)\)($detail)"}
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
    assert ($rows | all { not ($in.fixed and $in.root) }) $"platform-list: a key both fixed and set through root in ($platform.file)"

    if not $json { return ($rows | select key value source) }
    let label = if $platform.file == null { $PLATFORM_TARGET } else { $platform.file | path parse | get stem }
    {name: $PLATFORM_TARGET, label: $label, file: $platform.file, writable: $writable, options: $rows}
}

# Stores value (null: unset) at the platform key cell, validated like the whole file, only the key's lines rewritten.
export def platform-write [cell: list<string>, value: any]: nothing -> record {
    assert ($cell | is-not-empty) "platform-write: no key to store at"
    let target = $cell | prepend $PLATFORM_TARGET | str join "."
    let file = (platform-load $REPO).file
    let writable = file-writable $file

    if not $writable and not (root-settable $file) { error make {msg: (root-unsettable $file)} }
    let update = platform-update $REPO $file $cell $value

    if $update.updated != $update.text {
        if $writable { $update.updated | save-atomic $file } else { root-set $target $value ($value == null) }
    }

    let row = platform-rows $REPO (platform-load $REPO) | where key == ($cell | str join ".") | first
    assert (($row.source == "default") == ($value == null)) $"platform-write: ($target) is ($row.source)'s after storing ($value | to nuon)"
    {spec: $update.spec, value: $row.value, source: $row.source, changed: ($update.updated != $update.text)}
}

# A stored platform key's apply: an apply key pends until dot apply, a packages key until dot apply --packages.
export def --env platform-apply [target: string, set: record]: nothing -> nothing {
    assert ($target | str starts-with $"($PLATFORM_TARGET).") $"platform-apply: ($target) is no platform key"
    assert ($set.spec.apply in [live apply packages]) $"platform-apply: ($target) is applied by '($set.spec.apply)'"
    if $set.changed {
        # its load warns of an enable the new groups overrule; the key is stored, so an options error is only told too
        if $target == $"($PLATFORM_TARGET).groups" {
            try { pipeline-load $REPO user --only [] | ignore } catch {|e| log-warn $e.msg }
        }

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
