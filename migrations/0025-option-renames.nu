# desktop/quickshell.desktop_blur became desktop_privacy_blur, and qutebrowser's search_url base/xdg's machine option
# search_url, which names the query {query}: a custom profile's stored values follow, the url with a note where it goes.
use log.nu [log-warn]
use options.nu [options-file-set]
use state.nu [xdg]

export def up []: nothing -> nothing {
    let file = xdg config dotfiles options.nuon
    if not ($file | path exists) { return }
    let values = open $file
    let quickshell = $values | get --optional "desktop/quickshell" | default {}

    if "desktop_blur" in ($quickshell | columns) {
        options-file-set $file ["desktop/quickshell" desktop_privacy_blur] $quickshell.desktop_blur
        options-file-set $file ["desktop/quickshell" desktop_blur] null --remove
    }

    let qutebrowser = $values | get --optional "desktop/qutebrowser" | default {}
    if "search_url" not-in ($qutebrowser | columns) { return }
    options-file-set $file ["desktop/qutebrowser" search_url] null --remove

    if $qutebrowser.search_url != null {
        let url = $qutebrowser.search_url | str replace "{}" "{query}"
        log-warn $"qutebrowser's search_url is every browser's now, a machine option: dot set --machine base/xdg.search_url '($url)'"
    }
}
