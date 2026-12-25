#!/usr/bin/env -S nu --no-config-file
# close the editor on the project first: it rewrites project.godot on save

const REPO = path self | path expand | path dirname --num-levels 5
use std/assert
use ($REPO | path join scripts lib state.nu) [xdg]

const PLUGIN = "res://addons/godot_mcp/plugin.cfg"
const RUNTIME = 'MCPRuntime="*res://addons/godot_mcp/runtime/mcp_runtime.gd"'
const ENABLED = "enabled=PackedStringArray("

def ini-add [lines: list<string>, section: string, line: string]: nothing -> list<string> {
    assert ($section !~ '[\[\]]') $"godot-mcp-addon: the section ($section) brings its own brackets"
    assert ($line not-in $lines) $"godot-mcp-addon: ($line) is in the project already"
    let header = $"[($section)]"
    let at = $lines | enumerate | where item == $header | get --optional 0.index

    if $at == null { return ($lines ++ ["" $header "" $line]) }
    let rest = $lines | skip ($at + 1)
    let rest = if ($rest | get --optional 0) == "" { $rest | skip 1 } else { $rest }

    ($lines | take ($at + 1)) ++ ["" $line] ++ $rest
}

# Put the godot mcp addon into a project and enable it.
def main [project: path = "."]: nothing -> nothing {
    let project = $project | path expand
    let conf = $project | path join project.godot
    let addon = xdg data godot-mcp addons godot_mcp

    if not ($conf | path exists) { print --stderr $"godot-mcp-addon: no project.godot in ($project)"; exit 1 }

    if not ($addon | path join plugin.cfg | path exists) {
        print --stderr $"godot-mcp-addon: no addon at ($addon) \(dot apply --user programming/godot\)"
        exit 1
    }

    # rsync --delete empties the target of all the source lacks
    assert ($addon != ($project | path join addons godot_mcp)) $"godot-mcp-addon: ($addon) would be copied onto itself"
    mkdir ($project | path join addons)
    ^rsync -a --delete $"($addon)/" ($project | path join addons godot_mcp/)
    mut lines = open --raw $conf | lines

    if not ($lines | any { str contains $'"($PLUGIN)"' }) {
        let at = $lines | enumerate | where { $in.item | str starts-with $ENABLED } | get --optional 0.index

        $lines = if $at == null {
            ini-add $lines editor_plugins $'($ENABLED)"($PLUGIN)")'
        } else {
            let tail = $lines | get $at | str substring ($ENABLED | str length)..
            let sep = if ($tail | str starts-with ")") { "" } else { ", " }
            $lines | update $at $'($ENABLED)"($PLUGIN)"($sep)($tail)'
        }
    }

    if not ($lines | any { str starts-with "MCPRuntime=" }) { $lines = ini-add $lines autoload $RUNTIME }
    assert ($lines | any { str contains $'"($PLUGIN)"' }) "godot-mcp-addon: the plugin did not reach project.godot"
    $lines | to text | save --force $conf

    print $"godot-mcp-addon: enabled in ($project)"
}
