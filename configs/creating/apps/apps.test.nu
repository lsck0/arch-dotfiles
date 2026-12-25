#!/usr/bin/env -S nu --no-config-file
# The config files this module edits beside their app: gimprc, PhotoGIMP's seed, lmms's rc, gimp's theme in the palette.

use std/assert
use checks.nu [check checks-exit sandbox-dirs]
use mod.nu [
    GIMP_RENAMES GIMP_SCHEMES PHOTOGIMP_VERSION gimp-colors gimp-css gimp-theme-set gimp-welcome-seen lmms-has-workdir lmms-paths
    lmms-rc photogimp-seed
]
use ../../core/wallust/scripts/palette.nu [ACCENT_RATIO TEXT_RATIO hex-to-rgb palette-from-wal passes]

const THEMES = path self ../../../themes
const RELEASE = "3.2.6"

def gimprc-rows [root: path]: nothing -> list<record> {
    # [name, file before, file after]: theme-color-scheme set where it stands, the rest appended
    let theme = ["(theme \"wallust\")" "(icon-theme \"Default\")" "(prefer-symbolic-icons yes)"]
    let cases = [
        [name before after];
        ["no file" null ["(theme \"wallust\")" "(theme-color-scheme dark)" "(icon-theme \"Default\")" "(prefer-symbolic-icons yes)"]]
        [
            "set in place" "# mine\n(theme-color-scheme light)\n(undo-levels 9)\n"
            (["# mine" "(theme-color-scheme dark)" "(undo-levels 9)"] ++ $theme)
        ]
        ["no line end" "(undo-levels 9)" ["(undo-levels 9)" $theme.0 "(theme-color-scheme dark)" $theme.1 $theme.2]]
        [
            "a nested one" "(session\n    (theme-color-scheme light))\n"
            (["(session" "    (theme-color-scheme light))" $theme.0 "(theme-color-scheme dark)"] ++ ($theme | skip 1))
        ]
    ]

    let rows = $cases | enumerate | each {|c|
        let gimprc = $root | path join $"gimprc-($c.index)" gimprc
        mkdir ($gimprc | path dirname)
        if $c.item.before != null { $c.item.before | save $gimprc }
        gimp-theme-set $gimprc dark
        let once = open --raw $gimprc
        gimp-theme-set $gimprc dark
        assert equal (open --raw $gimprc) $once $"gimprc, ($c.item.name): a second run changes it"
        check $"gimprc, ($c.item.name)" $c.item.after ($once | lines)
    }

    assert (($rows | length) == ($cases | length)) "a gimprc case was not run"
    $rows
}

# The download is faked: a toolrc with 3.0's names, a gimprc that turns the welcome dialog back on.
def photogimp-rows [root: path]: nothing -> list<record> {
    let release = $env.XDG_CACHE_HOME | path join photogimp $PHOTOGIMP_VERSION PhotoGIMP-linux .config GIMP "3.0"
    let config = $root | path join GIMP "3.2"
    mkdir ($release | path join tool-options) $config
    let old = $GIMP_RENAMES | columns
    $old | each { $"\(\"($in)\" \"gimp-other-tool\"\)" } | to text | save ($release | path join toolrc)
    "(show-welcome-dialog yes)\n(undo-levels 200)\n" | save ($release | path join gimprc)
    "brush" | save ($release | path join tool-options gimp-brush)
    "my own" | save ($config | path join toolrc)

    photogimp-seed $config "3.2" $RELEASE

    let toolrc = open --raw ($config | path join toolrc)
    let gimprc = open --raw ($config | path join gimprc) | lines
    assert not ($old | any {|name| $toolrc | str contains $'"($name)"' }) "gimp 3.2 rejects the toolrc over a 3.0 tool name"
    assert ("(show-welcome-dialog yes)" not-in $gimprc) "PhotoGIMP turned the welcome dialog back on"

    [
        (check "photogimp: tools under their new names" ($GIMP_RENAMES | values) ($toolrc | lines | each { split row '"' | get 1 }))
        (check "photogimp: another tool keeps its name" true ($toolrc | str contains '"gimp-other-tool"'))
        (check "photogimp: a nested file" brush (open --raw ($config | path join tool-options gimp-brush)))
        (check "photogimp: its own settings stay" true ("(undo-levels 200)" in $gimprc))
        (check "photogimp: the release is seen" true ($"\(config-version \"($RELEASE)\"\)" in $gimprc))
        (check "photogimp: the replaced file is kept" 1 (
            glob $"($env.XDG_STATE_HOME)/**/*" --no-dir | where { (open --raw $in) == "my own" } | length
        ))
    ]
}

def lmms-rows [root: path]: nothing -> list<record> {
    let rc = $env.XDG_CONFIG_HOME | path join lmms lmmsrc.xml
    let workdir = $root | path join documents lmms
    assert not (lmms-rc | lmms-has-workdir) "a missing rc has a working dir"
    lmms-paths $workdir
    let fresh = lmms-rc

    let fallback = "<?xml version=\"1.0\"?>\n<!DOCTYPE lmms-config-file>\n<lmms version=\"1.2\"><app nanobar=\"1\"/>" + (
        $"<paths workingdir=\"($nu.home-dir)/lmms/\" vstdir=\"/vst\"/></lmms>\n")
    $fallback | save --force $rc
    let unset = lmms-rc | lmms-has-workdir
    lmms-paths $workdir
    let merged = lmms-rc
    assert (($merged.content | length) == 2) $"the rc has ($merged.content | length) elements, had app and paths"

    let paths = $merged.content | where tag == paths | first | get attributes

    [
        (check "lmms: a new rc" [paths $"($workdir)/"] ($fresh.content.0 | [$in.tag $in.attributes.workingdir]))
        (check "lmms: its own fallback counts as none" false $unset)
        (check "lmms: the other paths stay" {workingdir: $"($workdir)/", vstdir: "/vst"} $paths)
        (check "lmms: the other settings stay" "1" ($merged.content | where tag == app | first | get attributes.nanobar))
    ]
}

def theme-rows []: nothing -> list<record> {
    let low = glob ($THEMES | path join "*.json") | sort | each {|file|
        let p = open $file | palette-from-wal | reject light bg_conditioned | update cells { hex-to-rgb }
        let c = gimp-colors $p
        let pairs = [
            [text on ratio];
            [fg-color bg-color $TEXT_RATIO]
            [fg-color extreme-bg-color $TEXT_RATIO]
            [dimmed-fg-color extreme-bg-color $ACCENT_RATIO]
        ]
        $pairs | where {|r| not (passes ($c | get $r.text | hex-to-rgb) ($c | get $r.on | hex-to-rgb) $r.ratio) }
        | each {|r| $"($file | path parse | get stem): ($r.text) on ($r.on)" }
    } | flatten
    let css = $GIMP_SCHEMES | each {|scheme| gimp-css $scheme {} | lines }
    assert (($css | each { length } | uniq) == [1]) "a scheme without the palette's colours is more than its import"
    assert (($css | flatten | uniq | length) == ($GIMP_SCHEMES | length)) "two schemes import one file"
    [(check "gimp: text reads in every theme" [] $low)]
}

def main []: nothing -> nothing {
    let root = mktemp --directory --tmpdir dot-apps-test-XXXXXX
    let rows = try {
        with-env (sandbox-dirs $root) {
            assert ($env.XDG_CONFIG_HOME | str starts-with $root) "the test would edit the live configs"
            let welcome = $root | path join welcome gimprc
            gimp-welcome-seen $welcome $RELEASE
            let dismissed = [$"\(config-version \"($RELEASE)\"\)" "(show-welcome-dialog no)"]
            let seen = check "gimprc: the welcome dialog" $dismissed (open --raw $welcome | lines)
            (gimprc-rows $root) ++ [$seen] ++ (photogimp-rows $root) ++ (lmms-rows $root) ++ (theme-rows)
        }
    } catch {|e| rm --recursive --force $root; error make $e }
    rm --recursive --force $root
    assert not ($root | path exists) $"($root) is left behind"
    checks-exit apps.test $rows
}
