# base/xdg's dirs moved out of $HOME, shared with dot status, which reports a reclaim waiting for a manual merge.
use std/assert
use ../../../../scripts/lib/state.nu [home xdg]

# program: the file that shows the tool is installed; its link waits for it, and meta.inputs re-plans on an install
export const RECLAIM = [
    [name target mode program];
    # the install stage runs npm (obs, mason) before the session's environment.d exists; app-dirs.conf covers it after
    [.npm .cache/npm move /usr/bin/npm]
    # DOTNET_CLI_HOME moves the sdk's dir, but the runtime's X509 store hardcodes ~/.dotnet/corefx
    [.dotnet .local/share/dotnet link /usr/bin/dotnet]
    # these honour their *_HOME vars, but the install stage runs them before environment.d exists, so a link instead
    [.cargo .local/share/cargo link /usr/bin/cargo] [.rustup .local/share/rustup link /usr/bin/rustup]
    [.elan .local/share/elan link /usr/bin/elan] [.ghcup .local/share/ghcup link /usr/bin/ghcup]
    [.opam .local/share/opam link /usr/bin/opam]
    [.jai .local/share/jai link ~/.local/share/jai/bin/jai] [.kani .local/share/kani link /usr/bin/kani]
    [.nuget .local/share/nuget link /usr/bin/dotnet]
    [.subversion .config/subversion link /usr/bin/svn] [.cgdb .config/cgdb link /usr/bin/cgdb]
    [.android .local/share/android link ~/.local/share/android-sdk]
    [.mitmproxy .config/mitmproxy link /usr/bin/mitmproxy] [.proxychains .config/proxychains link /usr/bin/proxychains]
    [.msf4 .local/share/msf4 link /usr/bin/msfconsole] [.sliver .local/share/sliver link /usr/bin/sliver-server]
    [.sliver-client .local/share/sliver-client link /usr/bin/sliver-client] [.john .local/state/john link /usr/bin/john]
    [.tlaplus .local/share/tlaplus link /usr/bin/tla-toolbox]
    [.Macaulay2 .local/share/Macaulay2 link ~/.local/state/nix/profile/bin/M2] [.logseq .config/logseq link /usr/bin/logseq]
    [.zotero .local/share/zotero link /usr/bin/zotero]
    # the data dir latex/zotero's user.js names; a move, nothing reads ~/Zotero after it
    [Zotero .local/share/zotero/data move /usr/bin/zotero]
    # Proton Pass writes its native messaging host into every browser's dir, librewolf's without librewolf
    [.librewolf .local/share/librewolf link /usr/bin/proton-pass] [.mozilla .local/share/mozilla link /usr/bin/firefox]
    [.minecraft .local/share/minecraft link /usr/bin/minecraft-launcher]
    # the launcher script hardcodes its SCRIPT_HOME_DIR
    [.d2launcher .config/d2launcher link ~/.local/share/d2launcher/d2launcher]
    [.xlcore .local/share/xlcore link /usr/bin/xivlauncher-core] [.wine .local/share/wine link /usr/bin/wine]
    [.ZAP .local/share/ZAP link /usr/bin/zaproxy]
    # gtk reads ~/.themes and nss writes ~/.pki for whichever app links them
    [.themes .local/share/themes link /usr/lib/libgtk-3.so.0] [.pki .local/state/pki link /usr/lib/libnss3.so]
    [.task .local/state/task link /usr/bin/task] [.timewarrior .local/share/timewarrior link /usr/bin/timew]
    [.vscode-oss .local/share/vscode-oss link /usr/bin/codium]
    [.vscode-oss-shared .local/share/vscode-oss-shared link /usr/bin/codium]
    [.jd .local/share/jd link /usr/bin/jdownloader] [.nxc .local/share/nxc link /usr/bin/nxc]
    [.phoronix-test-suite .local/share/phoronix-test-suite link /usr/bin/phoronix-test-suite]
    [.renderdoc .local/state/renderdoc link /usr/bin/qrenderdoc]
    [.designer .local/state/designer link /usr/lib/qt6/bin/designer]
    [.epic .local/state/epic link ~/.local/share/unreal-engine] [.genius .config/genius link /usr/bin/genius]
    # unreal's zen cli writes its History and States there, mode 666 under the 700 home
    [.zen .local/state/zen link ~/.local/share/unreal-engine/Engine/Binaries/Linux/zen]
    [.idlerc .config/idlerc link /usr/bin/idle3] [.kismet .local/state/kismet link /usr/bin/kismet]
    [.mcp-inspector .local/state/mcp-inspector link /usr/bin/npm]
    [.netscanner .local/state/netscanner link /usr/bin/netscanner] [.nnd .local/state/nnd link /usr/bin/nnd]
    [.superseedr .local/state/superseedr link /usr/bin/superseedr] [.usdview .local/state/usdview link /usr/bin/usdview]
    [.lyx .config/lyx link /usr/bin/lyx] [.java .config/java link /usr/bin/java]
    [.gemini .local/share/gemini link /usr/bin/gemini] [.copilot .local/share/copilot link /usr/bin/copilot]
    # copilot's voice input keeps its downloaded speech model there
    [.github-copilot-cli .cache/github-copilot-cli link /usr/bin/copilot]
    # copilot's skills dir, which the skills cli fills (programming/caveman)
    [.agents .local/share/agents link /usr/bin/copilot]
    # honours HERMES_HOME, but programming/hermes runs it in the install stage before environment.d exists, so a link
    [.hermes .local/share/hermes link /usr/bin/hermes]
    [.caido-mcp .local/share/caido-mcp link /usr/bin/caido-mcp-server]
    [.lmmsrc.xml .config/lmms/lmmsrc.xml link-file /usr/bin/lmms]
    [.viminfo .local/state/vim/viminfo link-file /usr/bin/vim] [.gap_hist .local/state/gap/history link-file /usr/bin/gap]
    [.wget-hsts .local/state/wget-hsts link-file /usr/bin/wget]
    [.indentconfig.yaml .config/latexindent/indentconfig.yaml link-file /usr/bin/latexindent]
]

export def reclaim-target [r: record]: nothing -> path {
    assert ($r.target !~ '^[/~]') $"reclaim-target: ($r.target) is not relative to the home"
    assert (".." not-in ($r.target | path split)) $"reclaim-target: ($r.target) leaves the home"
    # a cache target follows XDG_CACHE_HOME, as app-dirs.conf's npm_config_cache does
    if ($r.target | str starts-with .cache/) {
        xdg cache ($r.target | str replace --regex '^\.cache/' '')
    } else {
        home $r.target
    }
}

export def reclaim-wanted [r: record]: nothing -> bool {
    # path expand would take a bare name from the current directory
    assert ($r.program =~ '^(/|~/)') $"reclaim-wanted: ($r.name) waits for ($r.program), which is no absolute path"
    $r.program | path expand | path exists
}

# The rows home-dirs leaves for a manual merge: both the dir in $HOME and its target exist.
export def reclaim-conflicts []: nothing -> list<record> {
    assert equal ($RECLAIM.name | uniq --repeated) [] "reclaim: a dir reclaimed twice"
    assert equal ($RECLAIM.target | uniq --repeated) [] "reclaim: two dirs share a target"
    assert ($RECLAIM.name | all { not ($in | str contains "/") }) "reclaim: a name below another dir of the home"
    $RECLAIM | where {|r| (home $r.name | path type) in [dir file] and (reclaim-target $r | path exists) }
}
