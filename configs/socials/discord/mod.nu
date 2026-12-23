use module.nu *
use ../spotify/mod.nu [spicetify-palette]
use ../../core/wallust/scripts/palette.nu [RADIUS_PX hex-rgb255 hex-to-rgb readable-on rgb-to-hex semantic]
use ../../core/wallust/scripts/font.nu [font-load]
use ../../base/nftables/mod.nu [DEVTOOLS_DIR devtools-guard devtools-port-args]

const DEVTOOLS_NAME = "discord"

# the guard file appearing (the system layer, after this) re-plans the devtools port
export const meta = {deps: [core/wallust], packages: {pacman: [discord discordo-git]}, inputs: [$"($DEVTOOLS_DIR)/($DEVTOOLS_NAME).nft"]}

const BOOTSTRAP = "/usr/share/discord/updater_bootstrap"
const BOOTSTRAP_TIMEOUT = "900"
const BOOTSTRAP_RUN = 'app=$(timeout "$1" "$2" --no-gui "$3" stable) && ln -sfn "$3/$app/Discord" "$3/Discord"'
const THEME = "config/wal.theme.css"
const VOICE_PLUGIN = "config/plugins/QuickshellVoiceStatus.plugin.js"
# the library LastMessageDate is built on: fetched while a plugin that needs it is picked
const PLUGIN_LIBRARY = {name: "BDFDB", url: "https://raw.githubusercontent.com/mwittrien/BetterDiscordAddons/368d78c137e8d6b65eb035330146ab3c8edf8d55/Library/0BDFDB.plugin.js", sha256: b19a521e026922750b882ecff61fe65413093b9b4d903798a1a9a08540ae3881} # committed 2026-11-10
const PLUGINS_ON_LIBRARY = ["LastMessageDate"]
# name: the plugin's @name, which betterdiscord keys plugins.json by; known before the fetch lands
const PLUGINS = [
    [name url sha256];
    ["LastMessageDate" "https://raw.githubusercontent.com/mwittrien/BetterDiscordAddons/368d78c137e8d6b65eb035330146ab3c8edf8d55/Plugins/LastMessageDate/LastMessageDate.plugin.js" 0e9404a2cd54e719e0dd59bb5d0407f1939adea4b1f38f5d44726e9b5a2d2783] # committed 2026-11-10
    ["ZipPreview" "https://raw.githubusercontent.com/TheLazySquid/BetterDiscordPlugins/c667994891992d74ca170a27a8dcc0292620def0/plugins/ZipPreview/ZipPreview.plugin.js" bab7ae415b55a417a73f6f17a5ec0401e575140355a46a3576c4d91fabadc016] # committed 2026-11-09
    ["DoNotTrack" "https://raw.githubusercontent.com/zerebos/BetterDiscordAddons/6d839d0ab65371819b081218bc43b09d7d6e762d/Plugins/DoNotTrack/DoNotTrack.plugin.js" 6731d7a48ec8226779abf8251a22dcde30121613f21ffc5fcf3f45ed3fce7293] # committed 2024-12-15
    ["BetterDoubleClickToEdit" "https://raw.githubusercontent.com/Atamol/BetterDiscordPlugins/efad6c53bfacaca5ae92d5133245e0b172351ae0/BetterDoubleClickToEdit/BetterDoubleClickToEdit.plugin.js" b1504afc91de74d675f8c7b91e79a99cf713e0a996aac47b592d0017fcd76726] # committed 2026-08-17
    ["DoubleClickToReply" "https://raw.githubusercontent.com/Atamol/BetterDiscordPlugins/4474ed05346b0b413ee69feaf941a834b84209ea/DoubleClickToReply/DoubleClickToReply.plugin.js" b3fe23523625b4d915418b79ae859f5b2fef7f617abc464ca718bdefaf110f6a] # committed 2026-06-04
    ["LaTeX Generator" "https://raw.githubusercontent.com/Avasay-Sayava/BetterDiscordPlugins/7c0d17c580c3614adf5957fd67ef1748fd5f3e3f/LaTeXGenerator/LaTeXGenerator.plugin.js" ad60d168c96036f55466dedc1e4337390fe465529b636470c64c8335ab2916a7] # committed 2026-11-18
    ["PriorityDM" "https://raw.githubusercontent.com/Snusene/BetterDiscordPlugins/a60205b18f394a2a2bf664194ab251532369dfc3/PriorityDM/PriorityDM.plugin.js" 8f527b1a8c3496fd3ff72a770e759597c37b13c066860194490fdb7c226beb7e] # committed 2026-05-21
    ["Incognito" "https://raw.githubusercontent.com/Snusene/BetterDiscordPlugins/5c92c540fa94e4f99731ca44b8b7995a41487a6c/Incognito/Incognito.plugin.js" 316eed9572ab7be2a1d56cd1bc68b2ab635f3b1d4bee00b53c6834e00a90edee] # committed 2026-11-20
    ["High-Res Profile Images" "https://raw.githubusercontent.com/Kawtious/HighResProfileImages/402830211b48dfd57ff4f4641722c29de2a9f279/HighResProfileImages.plugin.js" 7f4189573fd5bad08e47e3c087bba279b05022e37ab28d7e343918dfecd1ebda] # committed 2026-05-03
    ["OpenInApp" "https://raw.githubusercontent.com/fluzzeon/betterdiscord-OpenInApp/2b1f7c2c05af8abb16529dc9c248a224a15492c3/OpenInApp.plugin.js" 9910d9cfde13490328fb9387e2f02a222e090a679c82fec99590211e058cc7cc] # committed 2024-01-07
    ["SpotifyEnhance" "https://raw.githubusercontent.com/Skamt/BDAddons/bd3a9bb1630ae57cce608cbaa0cd60a73028a8ac/SpotifyEnhance/SpotifyEnhance.plugin.js" 968bc780312957ec16d503446f50454691bec8e172a24f9db8c6ff633c7037ce] # committed 2026-11-08
    ["Hide Chat Icons" "https://raw.githubusercontent.com/Farcrada/DiscordPlugins/c1250d3990ed3b9f1bf3518aa68050402929c52b/Hide-Chat-Icons/HideChatIcons.plugin.js" a3e3b4af105403b12b78a2168ad3a5adfecbe5f72d1dff06ed8c896cd259e085] # committed 2024-09-20
]
const PLUGINS_ALL = [$PLUGIN_LIBRARY] ++ $PLUGINS
const DEVTOOLS_KEY = "DANGEROUS_ENABLE_DEVTOOLS_ONLY_ENABLE_IF_YOU_KNOW_WHAT_YOURE_DOING"
# chrome devtools protocol on loopback while devtools is on, to inspect the live theme as fluxer's and spotify's are;
# on discord's launcher, as settings.json's chromiumSwitches take only discord's own list of bare flags
const DEVTOOLS_PORT = 9237

export const options = {
    plugins: {
        type: list<string>
        default: $PLUGINS.name
        doc: "Third-party BetterDiscord plugins fetched at their pins and enabled; empty for none (client mods break Discord's terms)"
        label: "BetterDiscord plugins"
        choices: $PLUGINS.name
        scope: user
    }
    devtools: {
        type: bool
        default: true
        doc: "Discord's devtools (ctrl+shift+i), to debug a plugin; the console is where self-XSS scams ask to paste code"
        label: "Devtools"
        scope: user
    }
}
const SETTINGS = {
    enableHardwareAcceleration: true
    offloadAdmControls: true
    asyncVideoInputDeviceInit: false
    enableLibOpenH264Electron: true
    openH264Enabled: true
}
const THEME_SLOTS = {
    accentcolor: button, backgroundprimary: main, backgroundsecondary: main
    backgroundsecondaryalt: main, backgroundtertiary: main, backgroundaccent: highlight
    backgroundfloating: main-elevated, textbrightest: text, textbrighter: text, textdark: subtext
}
const THEME_STATUS = {successcolor: ok, warningcolor: warn, dangercolor: error}

def betterdiscord-dir []: nothing -> path { xdg config BetterDiscord }

def addon-name [file: path]: nothing -> string {
    open --raw $file | lines | parse --regex '^\s*\*\s*@name\s+(?<name>.+)$' | get 0.name | str trim
}

# The picked plugins, with the library while one of them needs it.
def plugins-picked [picked: list<string>]: nothing -> table {
    let library = $PLUGINS_ON_LIBRARY | any { $in in $picked }
    $PLUGINS_ALL | where {|p| $p.name in $picked or ($library and $p.name == $PLUGIN_LIBRARY.name) }
}

export def link [cfg: record] {
    let config = xdg config discord
    let plugins = betterdiscord-dir | path join plugins
    let picked = plugins-picked $cfg.plugins
    let fetched = $picked | insert dest {|p| $plugins | path join ($p.url | path basename) }
    # a plugin taken off the list goes: its file removed, and off in plugins.json, which betterdiscord rewrites itself
    let dropped = $PLUGINS_ALL | where name not-in $picked.name | insert dest {|p| $plugins | path join ($p.url | path basename) }
    let leftover = $dropped.dest | where ($it | path exists)
    # betterdiscord adds a new addon disabled, keyed by its @name; the updater stays off, it would replace the pins
    let managed = $picked.name | append (addon-name $VOICE_PLUGIN)
    let data = betterdiscord-dir | path join data stable
    let plugin_states = $data | path join plugins.json
    let enabled = open-or-empty $plugin_states
    let disabled = $managed | where {|name| ($enabled | get --optional $name) != true }

    # betterdiscord reads plugins.json only at startup and rewrites it from memory: a running client keeps them off
    if ($disabled | is-not-empty) and (process-running Discord) {
        log-note $"discord: restart Discord or enable in BetterDiscord settings: ($disabled | str join ', ')"
    }

    let bootstrapping = process-running updater_bootstr
    let port = devtools-port-args $DEVTOOLS_NAME $DEVTOOLS_PORT

    [
        # on to debug the self-authored plugin in plugins/; the self-XSS risk is accepted on this own machine
        (json-merge ($config | path join settings.json) ({} | insert $DEVTOOLS_KEY $cfg.devtools | merge $SETTINGS))
        (if $cfg.devtools and ($port | is-not-empty) { desktop-exec discord.desktop /usr/bin/discord --args $port })
        (file-copy config/discordo.toml (xdg config discordo config.toml))
        # never beside a running bootstrap: they share one download dir
        (if not $bootstrapping and ($BOOTSTRAP | path exists) {
            let download = [sh -c $BOOTSTRAP_RUN discord-app $BOOTSTRAP_TIMEOUT $BOOTSTRAP $config]
            exec discord-app $download --creates ($config | path join Discord) --network
        })
        # in place: betterdiscord disables an addon whose file is renamed over, and misses changes through a symlink
        (file-copy $VOICE_PLUGIN ($plugins | path join ($VOICE_PLUGIN | path basename)) --in-place)
        ($fetched | each {|p| fetch-file $p.url $p.sha256 $p.dest --in-place })
        (json-merge $plugin_states (($managed | each {|name| json-set [$name] true }) ++ ($dropped.name | each {|name| json-set [$name] false })))
        (if ($leftover | is-not-empty) { exec "discord plugins drop" [rm --force ...$leftover] })
        (if "Incognito" in $picked.name {
            json-merge ($plugins | path join Incognito.config.json) [
                (json-set [settings blockReadReceipts] false)
                (json-set [settings blockUsageProfiling] false)
                (json-set [settings anonymiseFiles] false)
                # on, it patches IdleStore.isIdle/isAFK to false: discord never goes idle or away when the pc is left
                (json-set [settings disableIdle] false)
            ]
        })
        (json-merge ($data | path join themes.json) [(json-set [(addon-name $THEME)] true)])
        (json-merge ($data | path join settings.json) [(json-set [addons checkForUpdates] false)])
        # discord self-updates and relaunches past any wrapper, so the hook stays armed
        (user-hook betterdiscord-inject scripts/hook/betterdiscord-inject.nu --watch [
            "%h/.config/discord/Discord" "%h/.local/state/betterdiscord-modules"
        ])
        # discord's own cleanup deletes the openh264 build its host loads, so stream video fails to decode
        (user-hook discord-openh264 scripts/hook/openh264-restore.nu --watch [
            "%h/.config/discord/discord_asset_cache/openh264" "%h/.config/discord/Discord"
        ])
    ]
}

# CDP on DEVTOOLS_PORT has no auth: fw-devtools (base/nftables) keeps every uid but the desktop owners' off it
export def system [cfg: record] {
    if $cfg.devtools { devtools-guard $DEVTOOLS_NAME $DEVTOOLS_PORT }
}

export def theme [cfg: record, wallpaper: string] {
    # no palette yet: the live theme stays, never the template's placeholder colours
    let palette = spicetify-palette
    if $palette == null { return [] }
    let font = font-load
    let bg = $palette.main | hex-to-rgb
    # semantic's hue walk is bounded, so readable-on holds the text ratio
    let status = $THEME_STATUS | items {|var, role|
        {var: $var, hex: ($palette.button | hex-to-rgb | semantic $role $bg | readable-on $bg | rgb-to-hex)}
    }
    let colours = $THEME_SLOTS | items {|var, key| {var: $var, hex: ($palette | get --optional $key)} } | append $status
        | where hex != null | each {|c| {var: $c.var, value: ($c.hex | hex-rgb255 | str join ", ")} }
    let values = $colours ++ [
        {var: radius, value: $"($RADIUS_PX)px"} {var: font, value: $'"($font.family)"'} {var: font-scale, value: $font.scale}
    ]

    let text = $values | reduce --fold (open --raw $THEME) {|v, css|
        $css | str replace --regex --multiline ('^(\s*--' + $v.var + ':) .*$') $"${1} ($v.value);"
    }
    file-text (betterdiscord-dir | path join themes ($THEME | path basename)) $text --generated --in-place
}
