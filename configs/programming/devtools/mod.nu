use std/assert
use module.nu *
use ../../core/wallust/scripts/editor.nu [editor-roles]
use ../../core/wallust/scripts/palette.nu [palette-rgb]

export const meta = {
    packages: {
        pacman: [
            appimagetool-git asm-lsp ast-grep bat bc cdecl contrast cppcheck csvi-bin doxygen expect figlet glow go-yq gonzo
            graphviz grex heh help2man hyperfine identity jless jrnl lazyjira-bin lazymake-bin ls-horizons mdbook
            mermaid-cli miller minisign osmium-tool pastel phoronix-test-suite pipeline-gtk resvg rgx ripgrep serpl
            slides-git tesseract tesseract-data-deu tesseract-data-eng time tokei tokui typos vale yozefu
        ]
    }
}

# bat's own theme, as ansi's color8 sits near 3:1; delta and the man pager use it through bat's cache
const BAT_THEME = "wal"

export def link [cfg: record] {
    assert ("bat" in $meta.packages.pacman) "devtools: the cache is built by a bat this module does not install"

    [
        (shell-aliases devtools)
        (files-into (xdg config asm-lsp) config/.asm-lsp.toml)
        (files-into (xdg config typos) config/typos.toml)
        (file-render config/bat.conf (xdg config environment.d bat.conf) {BAT_THEME: $BAT_THEME})
        # a bat upgrade refuses the cache an older bat built from the theme verb's tmTheme
        (exec bat-cache [bat cache --build] --key (^bat --version | str trim)
            --requires (xdg config bat themes $"($BAT_THEME).tmTheme"))
    ]
}

# tmTheme scopes per role: the textmate names bat's syntaxes emit
const BAT_SCOPES = [
    [role scope];
    [comment "comment, punctuation.definition.comment"]
    [keyword "keyword, storage, keyword.operator.word"]
    [function "entity.name.function, support.function, meta.function-call"]
    [string "string, punctuation.definition.string"]
    [type "entity.name.type, entity.name.class, support.type, support.class, storage.type"]
    [constant "constant, constant.numeric, constant.language, constant.character"]
    [builtin "support.constant, variable.language"]
    [tag "entity.name.tag, markup.heading"]
    [property "entity.other.attribute-name, variable.other.member, meta.property-name"]
    [parameter "variable.parameter"]
    [punctuation "punctuation, keyword.operator"]
    [error "invalid"]
    [added "markup.inserted"]
    [removed "markup.deleted"]
    [changed "markup.changed"]
]

def tm-dict [entries: record]: nothing -> string {
    assert ($entries | is-not-empty) "devtools: an empty dict drops the scope's colour without a word"
    # bat skips a theme whose plist does not parse
    assert ($entries | values | all { $in !~ '[<&]' }) $"devtools: a value needs xml escaping: ($entries | to nuon)"
    $entries | items {|k, v| $"<key>($k)</key><string>($v)</string>" } | str join ""
}

def bat-theme [roles: record]: nothing -> string {
    let selectors = $BAT_SCOPES | get scope | each { split row ", " } | flatten
    assert equal ($selectors | uniq) $selectors "devtools: two roles colour one scope"
    assert equal ($BAT_SCOPES.role | uniq) $BAT_SCOPES.role "devtools: a role has two rows"
    let global = tm-dict {
        background: $roles.bg, foreground: $roles.fg, caret: $roles.fg, selection: $roles.selection
        lineHighlight: $roles.current, gutterForeground: $roles.line_number
    }

    let rules = $BAT_SCOPES | each {|r|
        let style = {foreground: ($roles | get $r.role)} | merge (if $r.role == comment { {fontStyle: italic} } else { {} })
        $"<dict><key>scope</key><string>($r.scope)</string><key>settings</key><dict>(tm-dict $style)</dict></dict>"
    } | str join "\n"

    [
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
        $"<plist version=\"1.0\"><dict><key>name</key><string>($BAT_THEME)</string><key>settings</key><array>"
        $"<dict><key>settings</key><dict>($global)</dict></dict>"
        $rules
        "</array></dict></plist>"
    ] | str join "\n"
}

export def theme [cfg: record, wallpaper: string] {
    let p = palette-rgb bat
    if $p == null { return [] }
    let roles = $p | editor-roles $p.bg
    let file = xdg config bat themes $"($BAT_THEME).tmTheme"
    assert ($roles.bg =~ '^#[0-9A-Fa-f]{6}$') $"devtools: bat and cppcheck take #rrggbb, not ($roles.bg)"
    assert ($roles.fg != $roles.bg) $"devtools: text and background are both ($roles.bg)"
    assert ($roles.current != $roles.bg) $"devtools: the current line in the background's ($roles.bg) does not show"

    [
        (file-text $file $"(bat-theme $roles)\n" --generated --then [bat cache --build])
        # cppcheck-gui's code view ignores the qt palette: its custom style takes the editor colors
        (ini-merge (xdg config Cppcheck Cppcheck-GUI.conf) {EditorStyle: {
            StyleType: Custom, StyleWidgetFG: $roles.fg, StyleWidgetBG: $roles.bg, StyleHighlightFG: $roles.current
            StyleLineNumFG: $roles.line_number, StyleLineNumBG: $roles.surface, StyleKeywordFG: $roles.keyword
            StyleClassFG: $roles.type, StyleQuoteFG: $roles.string, StyleCommentFG: $roles.comment
            StyleSymbolFG: $roles.fg, StyleSymbolBG: $roles.selection
        }})
    ]
}
