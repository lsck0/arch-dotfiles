# zotero left the AUR for extra; the installed zotero-bin provides zotero, so the install pass sees it met and keeps it
export const layer = "system"

export def up []: nothing -> nothing {
    if (^pacman -Q zotero-bin | complete).exit_code != 0 { return }
    # --ask 4 answers the conflict prompt: zotero-bin goes, zotero takes its files
    ^pacman -S --noconfirm --ask 4 zotero
}
