use module.nu *
use std/assert

# vpn-routed reads both
export const meta = {packages: {pacman: [yt-dlp]}, inputs: [configs/secrets/keys/protonvpn-netns.conf /usr/local/bin/yt-dlp]}

export const options = {
    download_dir: {
        type: path
        default: "~/downloads/yt-dlp"
        doc: "Directory downloads and the download archive go to"
        label: "Download directory"
        scope: user
    }
    container: {
        type: string
        default: mp4
        doc: "Container merged video and audio streams go into, --merge-output-format"
        label: "Container"
        choices: [avi flv mkv mov mp4 webm]
        scope: user
    }
    sub_langs: {
        type: list<string>
        default: ["en.*" "de.*"]
        doc: "Subtitle languages embedded, as regexes, --sub-langs"
        label: "Subtitle languages"
        scope: user
    }
    vpn_only: {
        type: bool
        default: true
        doc: ("Run yt-dlp only inside base/protonvpn-netns' namespace, never the bare route; without that namespace "
            + "yt-dlp and mpv's url playback run direct. Off drops the fail-closed wrapper and turns plain mpv's url "
            + "playback on, but the namespace's /usr/local/bin/yt-dlp shim still runs yt-dlp in the VPN")
        label: "VPN only"
    }
}

const SHIM = "/usr/local/bin/yt-dlp"
const WRAPPER = path self scripts/yt-dlp.sh

# Whether yt-dlp is held to the namespace: the option, and its config or shim present; desktop/mpv reads it too.
export def vpn-routed [cfg: record]: nothing -> bool {
    # the wrapper refuses to run without the shim this looks for
    assert (open --raw $WRAPPER | str contains $"\nSHIM=($SHIM)\n") $"yt-dlp: the wrapper looks for another shim than ($SHIM)"
    $cfg.vpn_only and ([(secret-path keys protonvpn-netns.conf) $SHIM] | any { path exists })
}

export def link [cfg: record] {
    assert ($cfg.container in $options.container.choices) $"yt-dlp: no container ($cfg.container)"
    let values = {DOWNLOAD_DIR: $cfg.download_dir, CONTAINER: $cfg.container, SUB_LANGS: ($cfg.sub_langs | str join ",")}
    let config = open --raw config/config
    let keys = $config | parse --regex '@(?<key>[A-Z_]+)@' | get key | uniq | sort
    assert equal $keys ($values | columns | sort) "yt-dlp: a placeholder without a value, or the reverse"
    assert ($config | str contains "--download-archive \"@DOWNLOAD_DIR@/") "yt-dlp: the archive would not follow the downloads"
    [
        (file-render config/config (xdg config yt-dlp config) $values)
        (if (vpn-routed $cfg) { link-commands scripts/yt-dlp.sh })
    ]
}
