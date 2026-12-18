use module.nu *

# cairo and pango draw, ffmpeg encodes, latex/latex's texlive typesets MathTex; python-cairo answers pycairo from the
# system site-packages, so nothing compiles in the venv
export const meta = {packages: {pacman: [ffmpeg pango python-cairo uv]}}

# MANIM_FROZEN cuts off its deps; bump both together
const MANIM_VERSION = "0.22.1" # 2026-10-27
const MANIM_FROZEN = "2026-10-28"
# $0 the venv, $1 the cutoff date, $2 the package; the system site-packages make the venv's python a superset of the
# system's, so nvim's pyright takes it for a project with no venv of its own (lib/python.lua)
const MANIM_BUILD = 'venv=$0 cutoff=$1 pkg=$2 && rm -rf "$venv.new" && uv venv --quiet --relocatable --system-site-packages --python /usr/bin/python3 "$venv.new" && uv pip install --quiet --python "$venv.new/bin/python" --exclude-newer "$cutoff" "$pkg" && "$venv.new/bin/python" -W ignore::SyntaxWarning -c "import manim" && rm -rf "$venv" && mv "$venv.new" "$venv"'

export def link [cfg: record] {
    if not (command-exists uv) { return [] }
    let venv = xdg data manim
    # an Arch python upgrade leaves a system-site-packages venv on the old minor version: rebuilt with it
    let python = ^/usr/bin/python3 -c "import sys; print(f'{sys.version_info[0]}.{sys.version_info[1]}')" | str trim

    [
        (exec manim-venv [sh -c $MANIM_BUILD $venv $MANIM_FROZEN $"manim==($MANIM_VERSION)"]
            --creates ($venv | path join bin manim) --key $"($MANIM_VERSION) ($MANIM_FROZEN) py($python)"
            --undo [rm -rf $venv] --network)
        (file-link ($venv | path join bin manim) ($nu.home-dir | path join .local bin manim))
    ]
}
