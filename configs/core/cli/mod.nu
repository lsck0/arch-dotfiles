use module.nu *
use std/assert

# arch-wiki-lite (wiki-search) and tealdeer keep the arch wiki and the tldr pages offline, beside man-db
export const meta = {
    packages: {pacman: [
        arch-wiki-lite bind bpftop caligula chafa clonezilla cmatrix croc direnv diskwatch dua-cli dwarfs dysk eza fd
        ffmpeg fzf gping gum ipython just kmon lazyjournal lolcat lshw mtools netkit-bsd-finger ntfs-3g
        ouch pandoc-cli parallel pdftk procs rar rsync rustnet s-tui sd socat sshfs sshpass superseedr tailspin
        tar-scripts tealdeer tparted-bin trippy usbtree ventoy-bin whois wiki-tui xdg-ninja xdg-user-dirs xdg-utils
        zoxide
    ]}
}

# the pages are data for offline lookups, not a cache to sweep: under XDG data, set as tealdeer's cache_dir
def tldr-dir []: nothing -> path {
    let dir = xdg data tealdeer
    assert not ($dir | str starts-with (xdg cache)) $"cli: ($dir) is swept with the cache, the offline pages with it"
    $dir
}

export def link [cfg: record] {
    let config = open --raw config/tealdeer.toml
    # toml refuses a table twice, and tldr then runs without its config
    assert not ($config | str contains "[directories]") "cli: tealdeer.toml has a directories table of its own"
    assert ($config | str ends-with "\n") "cli: the appended table would continue tealdeer.toml's last line"
    assert (($config | from toml | get updates.auto_update) == false) "cli: tldr would wait on the network, the timer updates it"
    [
        (shell-aliases cli)
        (file-text (xdg config tealdeer config.toml)
            ($config + $"\n[directories]\ncache_dir = \"(tldr-dir)\"\n"))
        (unit-timer tldr-update.timer "Weekly tldr pages refresh" --service --calendar weekly --delay 1h --enable --now)
        # the first fetch here, so the pages are there before the timer's first run
        (if (command-exists tldr) {
            exec tldr-pages [tldr --update] --creates (tldr-dir | path join tldr-pages) --network
        })
    ]
}
