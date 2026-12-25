use std/assert
use module.nu *

export const meta = {
    packages: {
        pacman: [
            difftastic git-absorb git-age git-filter-repo github-cli github-desktop-bin jujutsu lazygit lazyjj mergiraf
            onefetch pre-commit tig
        ]
    }
}

export def link [cfg: record] {
    let delta_config = xdg cache wal delta.gitconfig
    let lazygit = file-render config/lazygit.yml (xdg config lazygit config.yml) {DELTA_CONFIG: $delta_config}
    assert ($delta_config !~ '\s') $"vcs: lazygit splits the delta command at the blank in ($delta_config)"
    assert ($lazygit.content !~ '@[A-Z_]+@') "vcs: lazygit.yml keeps an unfilled placeholder"

    [
        (shell-aliases vcs)
        # --config instead of git's: core/git's theme colours, without its [delta] navigate, which breaks in lazygit
        $lazygit
        # its bundled electron predates 38 and would run on scaled xwayland, unlike every other electron app here
        (desktop-exec github-desktop.desktop /usr/bin/github-desktop --args [--ozone-platform-hint=auto])
    ]
}
