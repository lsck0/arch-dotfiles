# desktop/shimoji became desktop/shimeji: its import marker follows, so the packs are not imported twice
use state.nu [xdg]

export def up []: nothing -> nothing {
    let old = xdg state shimoji-manual-link.done
    if ($old | path exists) { mv --force $old (xdg state shimeji-manual-link.done) }
}
