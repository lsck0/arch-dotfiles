use module.nu *
use std/assert
use ../../core/wallust/scripts/font.nu [font-load]

export const meta = {
    packages: {
        pacman: [
            adobe-source-sans-fonts adobe-source-serif-fonts ebgaramond-otf inter-font maplemono-nf noto-fonts
            noto-fonts-emoji noto-fonts-extra otf-atkinsonhyperlegiblemono-nerd otf-aurulent-nerd otf-codenewroman-nerd
            otf-comicshanns-nerd otf-commit-mono-nerd otf-departure-mono otf-droid-nerd otf-firamono-nerd
            otf-geist-mono-nerd otf-hasklig-nerd otf-hermit-nerd otf-monaspace-nerd otf-opendyslexic-nerd
            otf-overpass-nerd terminus-font-ttf tex-gyre-fonts ttf-0xproto-nerd ttf-3270-nerd ttf-adwaitamono-nerd
            ttf-agave-nerd ttf-annotationmono-nerd ttf-anonymous-pro ttf-anonymouspro-nerd ttf-arimo-nerd
            ttf-arphic-ukai ttf-arphic-uming ttf-atkinson-hyperlegible ttf-atkinson-hyperlegible-next-variable
            ttf-baekmuk ttf-bigblueterminal-nerd ttf-bitstream-vera-mono-nerd ttf-bodoni-variable ttf-caladea
            ttf-cascadia-code ttf-cascadia-code-nerd ttf-cascadia-mono-nerd ttf-charis ttf-comic-mono-git ttf-cormorant
            ttf-cousine-nerd ttf-crimson ttf-crimson-pro ttf-crimson-pro-variable ttf-croscore ttf-d2coding-nerd
            ttf-daddytime-mono-nerd ttf-dejavu-nerd ttf-doulos-sil ttf-droid ttf-envycoder-nerd ttf-eurof
            ttf-fantasque-nerd ttf-fantasque-sans-mono ttf-fira-code ttf-fira-mono ttf-fira-sans ttf-firacode-nerd
            ttf-fraunces-variable ttf-geist-variable ttf-gentium ttf-gentium-book ttf-gentium-plus ttf-go-nerd
            ttf-gohu-nerd ttf-googlesanscode-nerd ttf-hack ttf-hack-nerd ttf-hanazono ttf-hannom ttf-heavydata-nerd
            ttf-iawriter-nerd ttf-ibm-plex ttf-ibmplex-mono-nerd ttf-impallari-libre-baskerville ttf-inconsolata
            ttf-inconsolata-go-nerd ttf-inconsolata-lgc-nerd ttf-inconsolata-nerd ttf-indic-otf ttf-input ttf-input-nerd
            ttf-instrument-serif ttf-intone-nerd ttf-iosevka-nerd ttf-iosevkaterm-nerd ttf-iosevkatermslab-nerd
            ttf-jetbrains-mono ttf-jetbrains-mono-nerd ttf-jigmo ttf-jost-variable ttf-juliamono ttf-junicode
            ttf-junicode-variable ttf-khmer ttf-lato ttf-lekton-nerd ttf-liberation-mono-nerd ttf-libertinus
            ttf-lilex-nerd ttf-linux-libertine ttf-linux-libertine-g ttf-literata ttf-martian-mono-nerd
            ttf-material-icons ttf-material-symbols-variable ttf-meslo-nerd ttf-mona-sans ttf-monaspace-frozen
            ttf-monaspace-variable ttf-monocraft-git ttf-monofur ttf-monofur-nerd ttf-monoid ttf-monoid-nerd
            ttf-mononoki-nerd ttf-montserrat ttf-mplus-nerd ttf-ms-fonts ttf-nerd-fonts-symbols
            ttf-nerd-fonts-symbols-mono ttf-newsreader ttf-noto-nerd ttf-nunito ttf-opensans ttf-overpass
            ttf-playfair-variable ttf-profont-nerd ttf-proggyclean-nerd ttf-recursive-nerd ttf-roboto ttf-roboto-mono
            ttf-roboto-mono-nerd ttf-sarasa-gothic ttf-sazanami ttf-scheherazade-new ttf-sharetech-mono-nerd
            ttf-sourcecodepro-nerd ttf-space-mono-nerd ttf-spectral ttf-stix-variable ttf-terminus-nerd
            ttf-tibetan-machine ttf-tinos-nerd ttf-ubuntu-font-family ttf-ubuntu-mono-nerd ttf-ubuntu-nerd
            ttf-victor-mono-nerd ttf-vlgothic ttf-work-sans-variable ttf-zed-mono-nerd
        ]
    }
}

const FONTS = [Cinzel.ttf KodeMono.ttf Tektur.ttf Vollkorn.ttf Vollkorn-Italic.ttf]
# one OFL license file per vendored family (Vollkorn and Vollkorn-Italic share one)
const LICENSES = [Cinzel.OFL.txt KodeMono.OFL.txt Tektur.OFL.txt Vollkorn.OFL.txt]

export def link [cfg: record] {
    let fonts = xdg data fonts
    let families = $FONTS | path parse | get stem | each { str replace --regex '-Italic$' '' } | uniq
    assert equal ($LICENSES | sort) ($families | each { $"($in).OFL.txt" } | sort) "link: a vendored family without its license"
    let decls = [
        ($FONTS | each {|f| file-copy $"config/($f)" ($fonts | path join $f) --then [fc-cache -f $fonts] })
        ($LICENSES | each {|f| file-copy $"config/($f)" ($fonts | path join $f) })
        # a drop-in, not fonts.conf: plasma's font settings rewrite that one
        (file-copy config/fonts.conf (xdg config fontconfig conf.d 50-dotfiles.conf))
    ]

    let targets = $decls | decls-flatten | get target
    assert equal ($targets | uniq --ignore-case) $targets "link: two fonts share one file name"
    $decls
}

# The theme's monospace family ahead of 50-dotfiles.conf's list: alias prepends, so the earlier file's family wins.
export def theme [cfg: record, wallpaper: string] {
    let font = font-load
    assert ($font.mono | is-not-empty) "theme: an empty family would match every font"
    assert ($font.family | is-not-empty) "theme: an empty family would match every font"
    let escape = {|family| $family | str replace --all "&" "&amp;" | str replace --all "<" "&lt;" }

    # strong: fontconfig scores a monospace ui font's genericfamily above a weak alias
    let conf = [
        '<?xml version="1.0"?>'
        '<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">'
        '<fontconfig>'
        $"  <alias><family>monospace</family><prefer><family>(do $escape $font.mono)</family></prefer></alias>"
        '  <match target="pattern">'
        '    <test name="family"><string>sans-serif</string></test>'
        $"    <edit name=\"family\" mode=\"prepend\" binding=\"strong\"><string>(do $escape $font.family)</string></edit>"
        '  </match>'
        '</fontconfig>'
    ] | to text

    assert equal ($conf | from xml --allow-dtd | get tag) fontconfig "theme: fontconfig drops a file that is no xml"
    [(file-text (xdg config fontconfig conf.d 49-dotfiles-font.conf) $conf --generated)]
}

export def system [cfg: record] {
    # a scan rule edits the fonts themselves, so it must reach the cache root builds for /usr/share/fonts
    let decls = [(file-copy config/sarasa-generic.conf /etc/fonts/conf.d/45-dotfiles-sarasa-generic.conf --then [fc-cache --system-only --force])]
    # fontconfig reads conf.d by name, and the scan rule belongs before 50-user.conf loads the user's lists
    assert (($decls.0.target | path basename) < "50-") $"system: ($decls.0.target) comes after 50-user.conf"
    $decls
}
