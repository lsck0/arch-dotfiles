# firefox's and chromium's search_url became base/xdg.search_url, which names the query {query}, and
# desktop/quickshell.desktop_blur desktop_privacy_blur: root's own platform options (a custom machine's) follow.
export const layer = "system"
use options.nu [ROOT_OPTIONS_DIR options-file-beside options-file-set]
use platform.nu [platform-file]

const REPO = path self ..
const BROWSERS = ["desktop/firefox" "desktop/chromium"]

export def up []: nothing -> nothing {
    let platform = platform-file $REPO
    if $platform == null { return }
    let file = options-file-beside $platform
    if not ($file | str starts-with $ROOT_OPTIONS_DIR) or not ($file | path exists) { return }
    let values = open $file
    let held = $BROWSERS | where {|id| "search_url" in ($values | get --optional $id | default {} | columns) }

    let url = $held | each {|id| $values | get $id | get search_url } | compact | get --optional 0
    if $url != null { options-file-set $file ["base/xdg" search_url] ($url | str replace "{searchTerms}" "{query}") }
    for id in $held { options-file-set $file [$id search_url] null --remove }

    let quickshell = $values | get --optional "desktop/quickshell" | default {}
    if "desktop_blur" in ($quickshell | columns) {
        options-file-set $file ["desktop/quickshell" desktop_privacy_blur] $quickshell.desktop_blur
        options-file-set $file ["desktop/quickshell" desktop_blur] null --remove
    }
}
