# Renders desktop/hyprland's config the way dot apply does, run by desktop.test.nu in a scratch HOME: for each record of
# sets (nuon), the module's options at their defaults with that record laid over them, its link and theme verbs' files
# written to $HOME/.config/hypr, then moved to $HOME/<n>.

use std/assert
use module.nu [decls-flatten]
use modules.nu [modules-discover]
use options.nu [options-resolve]
use ../../hyprland/mod.nu

const REPO = path self ../../../..
const HYPRLAND = path self ../../hyprland
const MODULE_ID = "desktop/hyprland"
const GROUPS = [base core desktop]

def main [sets: string]: nothing -> nothing {
    let modules = modules-discover $REPO $GROUPS
    let module = $modules | where id == $MODULE_ID | first
    let named = $module.meta.deps ++ ($module.meta.reads? | default [])
    let resolved = options-resolve ($modules | where id in ([$MODULE_ID] ++ $named)) {options_file: null, options: {}} null

    if ($resolved.errors | is-not-empty) { error make {msg: ($resolved.errors | str join "\n")} }

    let values = $resolved.rows | each {|r| {$r.id: $r.values} } | into record
    let deps = $named | where $it in ($values | columns) | each {|d| {$d: ($values | get $d)} } | into record
    let base = $values | get $MODULE_ID | insert deps $deps

    let config = $nu.home-dir | path join .config hypr
    assert (not ($config | path exists)) $"hyprland-render: ($config) is a real home's, it would be moved away"
    # the verbs read their sources relative to the module
    cd $HYPRLAND

    $sets | from nuon | enumerate | each {|set|
        let cfg = $base | merge $set.item
        [(mod link $cfg) (mod theme $cfg "")] | decls-flatten | where kind == file | each {|f|
            mkdir ($f.target | path dirname)
            if $f.source != null { cp $f.source $f.target } else { $f.content | save --force $f.target }
        }
        mv $config ($nu.home-dir | path join ($set.index | into string))
    } | ignore
}
