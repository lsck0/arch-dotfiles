use module.nu *
use std/assert

# cairo and pango draw, ffmpeg encodes, latex/latex's texlive typesets MathTex; python-cairo answers pycairo from the
# system site-packages, so nothing compiles in the venv
export const meta = {packages: {pacman: [ffmpeg pango python-cairo uv]}}

# MANIM_FROZEN cuts off its deps; bump both together
const MANIM_VERSION = "0.22.1" # 2026-10-27
const MANIM_FROZEN = "2026-10-28"
const IMPORT_WARNINGS = "ignore::SyntaxWarning"

export def link [cfg: record] {
    if not (command-exists uv) { return [] }
    let venv = xdg data manim
    assert (($MANIM_FROZEN | into datetime) < (date now)) $"manim: deps cut off at ($MANIM_FROZEN) are not cut off yet"
    assert ($MANIM_VERSION =~ '^\d+(\.\d+)+$') $"manim: ($MANIM_VERSION) pins no single release"

    [
        # the system site-packages make the venv's python a superset of the system's, so nvim's pyright takes it for a
        # project with no venv of its own (lib/python.lua); a python upgrade rebuilds it on the new minor version
        (venv-frozen manim-venv $venv $MANIM_FROZEN [$"manim==($MANIM_VERSION)"] --system-site --import manim
            --warning-filter $IMPORT_WARNINGS --entry manim)
        (file-link ($venv | path join bin manim) ($nu.home-dir | path join .local bin manim))
    ]
}
