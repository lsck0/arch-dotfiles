# Merged modules (flux and kani into verification, nietzschian into debugging, gimp and krita into creating/apps,
# dalamud into ffxiv, pd2 into d2launcher) hand their recorded exec and step outputs to the module that now declares
# them: left behind, the old record undoes them (rustup uninstalls the flux toolchain) and the new one runs them again
# (PhotoGIMP's seed over an edited gimp config). Files move without this: the engine forgets a claimed file.
use state.nu [state-dir save-atomic]

# old module, old target pattern, new module, new target (null keeps the old)
const MOVES = [
    [from target to rename];
    [programming/flux '^flux-toolchain ' programming/verification null]
    [programming/kani '^kani-setup$' programming/verification null]
    [programming/nietzschian '^install$' programming/debugging nietzschian-install]
    [creating/gimp '^seed$' creating/apps photogimp-seed]
    [creating/gimp '^welcome-seen$' creating/apps gimp-welcome-seen]
    [creating/krita '^resource-db$' creating/apps krita-resource-db]
    [gaming/dalamud '^seed$' gaming/ffxiv dalamud-seed]
    [gaming/dalamud '^dalamud-plugin-' gaming/ffxiv null]
    [gaming/pd2 '^pd2(-s14)?-prefix$' gaming/d2launcher null]
]

def record-file [module: string]: nothing -> path {
    state-dir | path join modules $module link.nuon
}

def record-load [module: string]: nothing -> record {
    let file = record-file $module
    if ($file | path exists) { open $file } else { {outputs: []} }
}

def record-save [module: string, record: record]: nothing -> nothing {
    let file = record-file $module
    mkdir ($file | path dirname)
    $record | to nuon | save-atomic $file
}

export def up []: nothing -> nothing {
    for move in $MOVES {
        let old = record-load $move.from
        let moving = $old.outputs | where {|o| $o.kind in [exec step] and $o.target =~ $move.target }
        if ($moving | is-empty) { continue }
        let renamed = $moving | each {|o| if $move.rename == null { $o } else { $o | update target $move.rename } }
        let new = record-load $move.to
        let taken = $new.outputs | get --optional target | default []
        let arriving = $renamed | where target not-in $taken
        record-save $move.to ($new | upsert outputs ($new.outputs | append $arriving))
        record-save $move.from ($old | update outputs ($old.outputs | where {|o| not ($o.kind in [exec step] and $o.target =~ $move.target) }))
    }
}
