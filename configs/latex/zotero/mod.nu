use module.nu *
use proc.nu [wait-until]
use ../../base/nftables/mod.nu [devtools-guard]

export const meta = {packages: {pacman: [zotero uv]}}

export const options = {mcp: $MCP_OPTION}

const ZOTERO_HOME = ".zotero/zotero"
# MCP_FROZEN cuts off its deps (mcp-uvx); bump both together
const MCP_VERSION = "0.15.2"
const MCP_FROZEN = "2026-11-02"
const BBT_VERSION = "9.0.77"
const BBT_URL = $"https://github.com/retorquere/zotero-better-bibtex/releases/download/v($BBT_VERSION)/zotero-better-bibtex-($BBT_VERSION).xpi"
const BBT_SHA256 = "a5f1d2baf8ff42c85761b7a3d8f6799ffc306f082e8024d5b83ce80e8592bd0b" # released 2026-11-03
const BBT_ID = "better-bibtex@iris-advies.com"
const BBT_TRANSLATOR_BIBTEX = "ca65189f-8815-4afe-8c8b-8c7c15f0edca"
const ZOTERO_USER_LIBRARY_ID = 1
const ZOTERO_PORT = 23119
const ZOTERO_SERVER = $"http://127.0.0.1:($ZOTERO_PORT)"
const BBT_READY = $"($ZOTERO_SERVER)/better-bibtex/cayw?probe=true"
const BBT_EXPORT = $"($ZOTERO_SERVER)/better-bibtex/export/library?/($ZOTERO_USER_LIBRARY_ID)/library.bibtex"
const PROFILE_TIMEOUT_S = 20
const EXPORT_TIMEOUT = 120sec
const READY_TIMEOUT = 90sec
const READY_POLL_INTERVAL = 1sec
const READY_PROBE_TIMEOUT = 2sec

# Better BibTeX's pref key for an auto-export to file: encodeURIComponent, then .!'()* as lowercase %xx.
def autoexport-key [file: path]: nothing -> string {
    $file | url encode --all
    | str replace --all "%2D" "-" | str replace --all "%5F" "_" | str replace --all "%7E" "~"
    | str replace --all "%2E" "%2e" | str replace --all "%2A" "%2a"
}

def autoexport-job [file: path]: nothing -> string {
    {
        enabled: true, type: library, id: $ZOTERO_USER_LIBRARY_ID, path: $file, status: done, recursive: false,
        error: "", translatorID: $BBT_TRANSLATOR_BIBTEX, exportNotes: false, useJournalAbbreviation: false
    } | to json --raw | to json --raw
}

export def link [cfg: record] {
    if not (command-exists zotero) { return [] }
    let home = $nu.home-dir | path join $ZOTERO_HOME
    let ini = $home | path join profiles.ini

    let profiles = if ($ini | path exists) {
        open --raw $ini | lines | parse "Path={path}" | get path | each {|p| $home | path join $p }
        | where ($it | path exists)
    } else { [] }

    let bib = xdg data zotero library.bib
    let xpi = $"extensions/($BBT_ID).xpi"
    # base/xdg moves an old ~/Zotero there
    let prefs = {DATA_DIR: (xdg data zotero data), EXPORT_KEY: (autoexport-key $bib), EXPORT_JOB: (autoexport-job $bib)}

    [
        # the timeout ends the headless first run on purpose: the profile it creates is the result
        (exec zotero-profile [sh -c $"timeout ($PROFILE_TIMEOUT_S) zotero --headless > /dev/null 2>&1; true"] --creates $ini)
        ($profiles | each {|dir|
            [(file-render config/user.js ($dir | path join user.js) $prefs) (fetch-file $BBT_URL $BBT_SHA256 ($dir | path join $xpi))]
        })
        # the auto-export runs only on a library change, so an unchanged library would never get its file
        (if ($profiles | is-not-empty) and not ($bib | path exists) {
            step library-export $bib --requires ($profiles | first | path join $xpi)
        })
        (if $cfg.mcp {
            (mcp-uvx zotero-mcp $"zotero-mcp-server==($MCP_VERSION)" $MCP_FROZEN [zotero-mcp serve] zotero_mcp.server
                --env-vars {ZOTERO_LOCAL: "true", ZOTERO_MCP_SCHEMA_REFRESH: "0", ZOTERO_NO_CLAUDE: "true"}
                --gate {probe: $"127.0.0.1:($ZOTERO_PORT)", app: Zotero})
        })
    ]
}

# the local API and Better BibTeX export the whole library unauthenticated: fw-devtools (base/nftables) keeps every
# uid but the desktop owners' off it
export def system [cfg: record] {
    devtools-guard zotero $ZOTERO_PORT
}

def bbt-ready []: nothing -> bool {
    (try { http get --max-time $READY_PROBE_TIMEOUT $BBT_READY } catch { "" }) == "ready"
}

# Exports the library to <bib> from a running zotero, else from a headless one started for it and stopped after.
export def library-export [bib: path]: nothing -> nothing {
    let started = if (bbt-ready) { null } else {
        let seconds = $EXPORT_TIMEOUT / 1sec | into int
        # timeout puts zotero in its own process group and passes a TERM on to all of it, the wrapper script included
        ^sh -c $"timeout ($seconds) zotero --headless >/dev/null 2>&1 & echo $!" | str trim | into int
    }

    # the ready deadline stays below EXPORT_TIMEOUT, so the export gets the rest before timeout ends zotero
    let ready = $started == null or (wait-until $READY_TIMEOUT $READY_POLL_INTERVAL { bbt-ready })

    let export = if $ready {
        mkdir ($bib | path dirname)
        try { http get --raw $BBT_EXPORT | save-atomic $bib; null } catch {|e| $e.msg }
    } else { "zotero's better bibtex did not answer; dot apply latex/zotero again once zotero starts" }

    # timeout already ended zotero when the export ran past EXPORT_TIMEOUT
    if $started != null and (ps | where pid == $started | is-not-empty) { ^kill $started }
    if $export != null { error make {msg: $export} }
}
