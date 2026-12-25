use module.nu *
use std/assert
use ../../core/yt-dlp/mod.nu [vpn-routed]

# core/yt-dlp's vpn-routed reads the two inputs
export const meta = {
    packages: {pacman: [mpv mpv-mpris]}, reads: [core/yt-dlp]
    inputs: [configs/secrets/keys/protonvpn-netns.conf /usr/local/bin/yt-dlp]
}

export const options = {
    ytdl_max_height: {
        type: int
        default: 2160
        doc: "Max video height yt-dlp fetches for a stream (ytdl-format height filter, pixels); applies to mpv-stream, plain mpv runs no yt-dlp"
        label: "Max stream quality (px)"
        scope: user
    }
    hwdec: {
        type: string
        default: "auto-safe"
        choices: [auto-safe auto vaapi nvdec vulkan no]
        doc: "Hardware video decoding (mpv hwdec)"
        label: "Hardware decoding"
    }
}

export def link [cfg: record] {
    let screenshots = $nu.home-dir | path join pictures screenshots
    let main = file-render config/mpv.conf (xdg config mpv mpv.conf) {
        YTDL_MAX_HEIGHT: $cfg.ytdl_max_height, SCREENSHOTS: $screenshots, HWDEC: $cfg.hwdec
        YTDL: (if (vpn-routed $cfg.deps."core/yt-dlp") { "no" } else { "yes" })
    }
    assert ($main.content !~ '@[A-Z_]+@') "mpv: a placeholder of mpv.conf no value fills"
    # core/yt-dlp's wrapper at /usr/local/bin would try to enter the vpn namespace from mpv
    assert ($main.content =~ 'ytdl_path=/usr/bin/yt-dlp') "mpv: ytdl runs another yt-dlp than the package's"

    [
        $main
        (file-copy config/scripts/load-error.lua (xdg config mpv scripts load-error.lua))
        (exec mpv-screenshots [mkdir -p $screenshots] --creates $screenshots)
    ]
}
