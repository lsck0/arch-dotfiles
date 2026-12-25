#!/usr/bin/env -S nu --no-config-file
# Han under sans-serif takes Sarasa's Chinese, a lang tag its region, a symbol DejaVu, emoji the colour font.

use std/assert

const DIR = path self .

const CASES = [
    [pattern want];
    ["sans-serif" "Roboto"]
    ["sans-serif:charset=4e2d" "Sarasa Gothic SC"]
    ["Noto Sans:charset=4e2d" "Sarasa Gothic SC"]
    ["sans-serif:lang=zh-cn" "Sarasa Gothic SC"]
    ["sans-serif:lang=ja" "Sarasa Gothic J"]
    ["sans-serif:lang=ko" "Sarasa Gothic K"]
    ["monospace:charset=4e2d" "Sarasa Mono SC"]
    ["sans-serif:charset=2192" "DejaVu Sans"]
    ["sans-serif:lang=und-zsye" "Noto Color Emoji"]
]

def main [] {
    if (which fc-match fc-cache | length) < 2 or (^fc-list "Sarasa Gothic SC" family | str trim | is-empty) {
        print "fonts.test: skipped, no fontconfig or Sarasa Gothic"
        return
    }

    let dir = mktemp --directory --tmpdir fonts-test.XXXXXX
    # fonts.conf alone as 50-user.conf loads it, the scan rule ahead as 45-*; an own cache, the system's lacks the rule
    mkdir ($dir | path join fontconfig conf.d)
    cp ($DIR | path join config fonts.conf) ($dir | path join fontconfig conf.d 50-dotfiles.conf)
    let conf = $dir | path join fonts.conf

    [
        '<?xml version="1.0"?>'
        '<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">'
        '<fontconfig>'
        '<dir>/usr/share/fonts</dir>'
        $"<include>($DIR | path join config sarasa-generic.conf)</include>"
        '<include ignore_missing="yes">/etc/fonts/conf.d</include>'
        $"<cachedir>($dir | path join cache)</cachedir>"
        '</fontconfig>'
    ] | to text | save $conf

    # root builds the system's cache without any user drop-in, and a font's genericfamily is fixed there
    mkdir ($dir | path join root)
    with-env {FONTCONFIG_FILE: $conf, XDG_CONFIG_HOME: ($dir | path join root)} { ^fc-cache }

    assert ($dir | path join cache | path exists) "fonts.test: fc-cache built nothing, the cases would read the system's cache"
    let failed = with-env {FONTCONFIG_FILE: $conf, XDG_CONFIG_HOME: $dir} {
        $CASES | each {|c|
            let got = ^fc-match $c.pattern family | split row "," | first
            if $got != $c.want { $"($c.pattern): ($got), want ($c.want)" }
        } | compact
    }

    rm --recursive $dir
    for line in $failed { print --stderr $"fonts.test: ($line)" }
    if ($failed | is-not-empty) { error make {msg: $"fonts.test: ($failed | length) fallbacks off"} }
}
