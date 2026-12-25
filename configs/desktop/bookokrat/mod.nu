use module.nu *
use std/assert

# config.yaml's synctex_editor runs sioyek's synctex-edit
export const meta = {deps: [latex/sioyek], packages: {pacman: [bookokrat-bin]}}

const SEED = path self config/config.yaml

def config-file []: nothing -> path { xdg config bookokrat config.yaml }

export def link [cfg: record] {
    let dest = config-file
    let seed = open $SEED
    assert ("custom_themes" not-in $seed) "bookokrat: the seed's own themes, which theme merges in from wallust"
    assert ($seed.synctex_editor =~ '\{file\}.*\{line\}') $"bookokrat: synctex_editor names no file and line: ($seed.synctex_editor)"
    # seeded once: bookokrat rewrites config.yaml at runtime, so a repo edit only reaches a fresh install
    exec bookokrat-seed [install -Dm644 $SEED $dest] --creates $dest
}

# Merged, not rendered: only the selected theme, its scheme and the synctex editor are forced.
export def theme [cfg: record, wallpaper: string] {
    let file = config-file
    let scheme_file = xdg cache wal colors-bookokrat.yaml

    if not ($file | path exists) or not ($scheme_file | path exists) { return [] }
    let editor = open $SEED | get synctex_editor
    let scheme = open $scheme_file
    assert ($scheme.scheme | is-not-empty) $"bookokrat: ($scheme_file) names no scheme"
    assert ($file != $scheme_file) "bookokrat: the merge would overwrite wallust's colours"
    let config = open $file
    let current = $config.custom_themes? | default [] | where scheme == $scheme.scheme
    let merged = $config.theme? == $scheme.scheme and $current == [$scheme] and $config.synctex_editor? == $editor

    step bookokrat-config-merge $file $scheme_file $editor --done=$merged
}

export def bookokrat-config-merge [file: path, scheme_file: path, synctex_editor: string]: nothing -> nothing {
    let scheme = open $scheme_file
    let config = open $file
    let others = $config.custom_themes? | default [] | where scheme != $scheme.scheme

    let merged = $config | upsert theme $scheme.scheme | upsert custom_themes ($others | append $scheme)
        | upsert synctex_editor $synctex_editor
    let selected = $merged.custom_themes | where scheme == $merged.theme

    assert equal $selected [$scheme] $"bookokrat-config-merge: ($merged.theme) picks more than wallust's theme"
    assert equal ($config | columns | where $it not-in ($merged | columns)) [] "bookokrat-config-merge: a setting lost"
    assert equal ($merged | to yaml | from yaml) $merged "bookokrat-config-merge: the yaml reads back as something else"
    assert ($synctex_editor | is-not-empty) "bookokrat-config-merge: no synctex editor"
    $merged | to yaml | save --force $file
}
