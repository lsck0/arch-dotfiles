use module.nu *

export const meta = {
    packages: {
        # xorg-fonts-misc: texlive's xdvi exits without the core X font 9x15 its file selector asks for
        pacman: [
            biber bibiman-bin bisemutium-git lyx perl-file-homedir perl-yaml-tiny tectonic texlab texlive texlive-lang texmaker
            xorg-fonts-misc
        ]
    }
}

const NAMES_DB = "luatex-cache/generic/names/luaotfload-names.lua.gz"
# the first scan reads every installed font: 10 min idle, past converge's 20min beside the install stage's builds
const NAMES_TIMEOUT = 60min

export def link [cfg: record] {
    let names = $env.TEXMFVAR | path join $NAMES_DB
    [
        (file-copy config/latexmkrc (xdg config latexmk latexmkrc))
        (if (which luaotfload-tool | is-not-empty) {
            exec luaotfload-names [luaotfload-tool --update] --creates $names --timeout $NAMES_TIMEOUT
        })
    ]
}
