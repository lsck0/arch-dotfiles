use module.nu *
use std/assert

export const meta = {
    packages: {
        # xorg-fonts-misc: texlive's xdvi exits without the core X font 9x15 its file selector asks for
        pacman: [
            biber bibiman-bin bisemutium-git lyx perl-file-homedir perl-yaml-tiny tectonic texlab texlive texlive-lang texmaker
            xorg-fonts-misc
        ]
    }
}

# lualatex margin ornaments, header.sty's florilegium option; in no package repo, so its own files link into TEXMFHOME
const FLORILEGIUM = {url: "https://github.com/kevinraymond/florilegium", commit: "a50b0a27d50b6aa385594d00b94b0682c5aa1084"} # v2.2.0, 2026-12-09
const NAMES_DB = "luatex-cache/generic/names/luaotfload-names.lua.gz"
# the first scan reads every installed font: 10 min idle, past converge's 20min beside the install stage's builds
const NAMES_TIMEOUT = 60min

export def link [cfg: record] {
    assert ($FLORILEGIUM.commit =~ '^[0-9a-f]{40}$') $"link: ($FLORILEGIUM.commit) is no full commit, a branch or tag moves"
    let names = $env.TEXMFVAR | path join $NAMES_DB
    let florilegium = xdg data florilegium
    # only the package's own files: its tree also holds demo .tex files that would shadow others on the TeX path
    let sources = glob ($florilegium | path join "{florilegium.sty,florilegium*.lua,tikzlibraryflorilegium*.code.tex}")
    # tex/latex, not tex/lualatex: pdflatex reads the pure-TikZ library (\usetikzlibrary{florilegium}) too
    let target = xdg data texmf tex latex florilegium
    let decls = [
        (fetch-git $FLORILEGIUM.url $FLORILEGIUM.commit $florilegium)
        ...($sources | each {|f| file-link $f ($target | path join ($f | path basename)) })
        (file-copy config/latexmkrc (xdg config latexmk latexmkrc))
        (if (command-exists luaotfload-tool) {
            exec luaotfload-names [luaotfload-tool --update] --creates $names --timeout $NAMES_TIMEOUT
        })
    ]

    let inside = $decls | compact | where kind == link | get target | path basename
    assert ($inside | all { $in | str contains "florilegium" }) $"link: ($inside) would shadow a package's file on the TeX path"
    $decls
}
