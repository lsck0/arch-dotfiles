pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import "Palette.js" as Palette

// shown player: pinned; else last started playing; else, all paused, the one shown before; else the last played
Singleton {
  id: root

  property string pinnedPlayer: ""

  readonly property string browserIntegrationBus: "plasma-browser-integration"

  function duplicateScore(p) {
    // playing outweighs all metadata
    const score = (p.playbackState === MprisPlaybackState.Playing ? 16 : 0) + (p.trackArtUrl ? 4 : 0)
      + (p.trackArtist ? 4 : 0) + (p.lengthSupported && p.length > 0 ? 2 : 0) + (p.trackTitle ? 1 : 0)
    console.assert(score >= 16 === (p.playbackState === MprisPlaybackState.Playing),
      "duplicateScore: metadata outweighs playing", score)
    return score
  }

  // a browser tab without media metadata reports its site's address as the album or artist: no tag then
  function tag(v) {
    console.assert(typeof v !== "object" || v === null, "tag: takes text, not", v)
    return /^[a-z]+:\/\//i.test(String(v || "")) ? "" : String(v || "")
  }

  function isBrowserIntegration(p) {
    console.assert(!!p, "isBrowserIntegration: no player")
    const browser = String(p.dbusName || "").indexOf(browserIntegrationBus) !== -1
    console.assert(!browser || p.dbusName.indexOf("playerctld") < 0,
      "isBrowserIntegration: a proxy reads as the browser", p.dbusName)
    return browser
  }

  // OBS's browser sources and idle media sessions (a closed tab, a chat webview: no title, not playing) are no media
  function isNoise(p) {
    console.assert(typeof p.identity === "string", "isNoise: a player without its name", p.dbusName)
    console.assert(p.playbackState !== undefined, "isNoise: no player", p)
    var name = String(p.identity || "") + " " + String(p.desktopEntry || "")
    if (/\bobs\b|obsproject/i.test(name)) return true
    return !p.trackTitle && p.playbackState !== MprisPlaybackState.Playing
  }

  // playerctld only proxies the others
  function isIgnored(p) {
    const ignored = String(p.dbusName || "").indexOf("playerctld") !== -1 || isNoise(p)
    console.assert(ignored || !!p.trackTitle || p.playbackState === MprisPlaybackState.Playing,
      "isIgnored: keeps a player with nothing to show", p.dbusName)
    return ignored
  }

  // one player per bus, a browser tab and its plasma-browser-integration twin folded by identity into the richer one
  readonly property var players: {
    var values = Mpris.players ? Mpris.players.values : [] // qmllint disable missing-property
    var seen = ({})
    var kept = []
    for (let i = 0; i < values.length; i++) {
      let p = values[i]
      let bus = String(p.dbusName || "")
      let key = bus || String(p.identity || i)
      if (seen[key] || isIgnored(p)) continue
      seen[key] = true
      let identity = String(p.identity || "").toLowerCase().trim()
      let twin = identity ? kept.findIndex(held => String(held.identity || "").toLowerCase().trim() === identity
        && (isBrowserIntegration(p) || isBrowserIntegration(held))) : -1
      if (twin === -1) kept.push(p)
      else if (duplicateScore(p) > duplicateScore(kept[twin])) kept[twin] = p
    }
    return kept
  }

  property string lastShownPlayer: ""

  property var player: null

  // bus -> order in which it last started playing, and the buses playing at the last look; plain maps, read only here
  property var startedAt: ({})
  property var wasPlaying: ({})
  property int startCount: 0

  function startOf(p) {
    console.assert(typeof p.dbusName === "string", "startOf: no player's bus", p.dbusName)
    const order = root.startedAt[p.dbusName] || 0
    console.assert(order <= root.startCount, "startOf: started after the last start", order, root.startCount)
    return order
  }
  function latest(list) {
    const last = list.reduce((best, p) => !best || startOf(p) > startOf(best) ? p : best, null)
    console.assert((last === null) === (list.length === 0), "latest: found none among", list.length)
    console.assert(list.every(p => startOf(p) <= startOf(last)), "latest: a later player was passed over")
    return last
  }

  function pickPlayer() {
    var byBus = name => name ? players.find(p => p.dbusName === name) : undefined
    const picked = byBus(pinnedPlayer) || latest(players.filter(p => p.playbackState === MprisPlaybackState.Playing))
      || byBus(lastShownPlayer) || latest(players.filter(p => startOf(p) > 0)) || players[0] || null
    console.assert(picked === null || players.includes(picked), "pickPlayer: a player that is gone")
    console.assert(picked !== null || players.length === 0, "pickPlayer: none of the players taken", players.length)
    console.assert(!byBus(pinnedPlayer) || picked.dbusName === pinnedPlayer,
      "pickPlayer: the pinned player was passed over", pinnedPlayer)
    return picked
  }

  function updatePlayer() {
    var next = pickPlayer()
    if (next !== player) player = next
    lastShownPlayer = player ? player.dbusName : ""
    console.assert(player !== null || lastShownPlayer === "",
      "updatePlayer: remembers a player while none shows", lastShownPlayer)
    console.assert(player === next, "updatePlayer: shows another player than was picked")
  }

  // stamps each player that went to playing since the last look and forgets the vanished
  function notePlayback() {
    var values = Mpris.players ? Mpris.players.values : [] // qmllint disable missing-property
    var now = ({})
    var started = []
    for (let i = 0; i < values.length; i++) {
      let p = values[i]
      if (p.playbackState !== MprisPlaybackState.Playing || isIgnored(p)) continue
      now[p.dbusName] = true
      if (!root.wasPlaying[p.dbusName]) started.push(p.dbusName)
    }
    console.assert(started.every(bus => now[bus]), "notePlayback: a player started that does not play", started)
    var stamps = ({})
    for (let i = 0; i < values.length; i++) {
      let bus = values[i].dbusName
      if (root.startedAt[bus]) stamps[bus] = root.startedAt[bus]
    }
    for (let i = 0; i < started.length; i++) stamps[started[i]] = ++root.startCount
    root.startedAt = stamps
    root.wasPlaying = now
    console.assert(Object.keys(stamps).length <= values.length, "notePlayback: a vanished player keeps its order")
    console.assert(started.every(bus => root.startedAt[bus] <= root.startCount),
      "notePlayback: a start without its order", started)
    console.assert(root.startCount >= started.length, "notePlayback: more players started than were counted", started)
  }

  readonly property string playbackKey: Array.from(Mpris.players ? Mpris.players.values : []) // qmllint disable missing-property
    .map(p => p.dbusName + ":" + p.playbackState).join(";")

  onPlaybackKeyChanged: {
    notePlayback()
    updatePlayer()
  }
  onPinnedPlayerChanged: updatePlayer()

  onPlayersChanged: {
    notePlayback()
    if (pinnedPlayer && !players.some(p => p.dbusName === pinnedPlayer)) pinnedPlayer = ""
    updatePlayer()
  }

  Component.onCompleted: {
    notePlayback()
    updatePlayer()
    refreshArt()
  }

  readonly property bool playing: player !== null && player.playbackState === MprisPlaybackState.Playing

  readonly property string artUrl: {
    if (!player) return ""
    // only a remote image or a local file: some players report a bare directory (file:///, file://) for no cover
    var art = String(player.trackArtUrl || "")
    if (/^https?:\/\/./i.test(art) || /^file:\/\/\/.*[^\/]$/.test(art)) return art
    var url = String((player.metadata && player.metadata["xesam:url"]) || "")
    var m = url.match(/(?:youtube\.com\/(?:watch\?(?:.*&)?v=|shorts\/)|youtu\.be\/)([\w-]{11})/)
    return m ? "https://i.ytimg.com/vi/" + m[1] + "/mqdefault.jpg" : ""
  }

  readonly property string artCacheDir: Paths.runtimeDir + "/quickshell-mediaart"
  readonly property int artCacheKeep: 50
  // curl >= 8.4 aborts at this size even without a sent length, and its exit code throws the partial body away
  readonly property int artBytesMax: 10 * 1024 * 1024
  readonly property string artFetchCheck: "[ -e /run/trusted-network ]"
    + " && ! ip link show proton0 >/dev/null 2>&1 && ! ip link show wg0 >/dev/null 2>&1"
    + " && ! systemctl -q is-active tor-router.service && ! systemctl --user -q is-active anonymous-socks-tor.service"
  readonly property int artTriesMax: 2

  // a local file url the art Image loads, empty while a remote cover is fetched or when there is none
  property string artSource: ""
  // the next fetch's url and the running or last one's: an exit of a fetch for an earlier url never sets the source
  property string artFetchedUrl: ""
  property string artRunUrl: ""
  property int artTries: 0

  function artIsRemote(url) {
    console.assert(typeof url === "string", "artIsRemote: takes a url, not", url)
    return /^https?:\/\//i.test(url)
  }
  function artCacheFileFor(url) {
    console.assert(root.artCacheDir.startsWith("/"), "artCacheFileFor: the cache's path is relative", root.artCacheDir)
    const file = root.artCacheDir + "/" + Qt.md5(url)
    console.assert(file.length === root.artCacheDir.length + 33, "artCacheFileFor: no md5 as the name", file)
    return file
  }

  function fetchArt(url) {
    console.assert(artIsRemote(url), "fetchArt: nothing to fetch", url)
    console.assert(root.artTries <= root.artTriesMax, "fetchArt: past the last try", root.artTries)
    artProc.running = false
    root.artFetchedUrl = url
    console.assert(artProc.command[5] === artCacheFileFor(url),
      "fetchArt: would save it as another cover", artProc.command[5])
    console.assert(artProc.command[6] === url, "fetchArt: would fetch another cover", artProc.command[6])
    artProc.running = true
  }

  // reads only artUrl itself: the bindings derived from it may not have caught up yet inside onArtUrlChanged
  function refreshArt() {
    console.assert(root.artTriesMax > 0, "refreshArt: a broken cover would never be fetched again")
    var url = root.artUrl
    root.artTries = 0
    root.artSource = ""
    console.assert(root.artSource === "", "refreshArt: the old cover stays up", root.artSource)
    if (artIsRemote(url)) { fetchArt(url); return }
    artProc.running = false
    console.assert(url === "" || url.startsWith("file:///"), "refreshArt: neither a remote nor a local cover", url)
    root.artSource = url
  }

  // a cached cover that fails to decode is dropped and fetched again, a bounded number of times
  function artFailed() {
    if (!artIsRemote(root.artUrl) || root.artTries >= root.artTriesMax) return
    root.artTries += 1
    console.assert(root.artTries <= root.artTriesMax, "artFailed: past the last try", root.artTries)
    root.artSource = ""
    console.assert(artCacheFileFor(root.artUrl).startsWith(root.artCacheDir + "/"),
      "artFailed: would remove a file outside the cache", root.artUrl)
    console.assert(artDropProc.command[3] === artCacheFileFor(root.artUrl),
      "artFailed: would remove another cover", artDropProc.command[3])
    artDropProc.running = true
  }

  onArtUrlChanged: refreshArt()

  Process {
    id: artDropProc
    command: ["rm", "-f", "--", root.artCacheFileFor(root.artUrl)]
    onExited: if (root.artIsRemote(root.artUrl)) root.fetchArt(root.artUrl)
  }

  Process {
    id: artProc
    command: ["sh", "-c",
      "d=$1 f=$2; if ! { " + root.artFetchCheck + "; }; then rm -rf -- \"$d\"; exit 1; fi; " +
      "[ -s \"$f\" ] && exit 0; mkdir -p -m 700 -- \"$d\" || exit 1; " +
      "curl -sfL --proto =https,http --max-redirs 3 --max-time 8 --max-filesize " + root.artBytesMax +
      " -o \"$f.part\" \"$3\" && [ -s \"$f.part\" ] && mv -f -- \"$f.part\" \"$f\" " +
      "|| { rm -f -- \"$f.part\"; exit 1; }; " +
      "ls -1t -- \"$d\" | tail -n +" + (root.artCacheKeep + 1) + " | while IFS= read -r o; do rm -f -- \"$d/$o\"; done",
      "sh", root.artCacheDir, root.artCacheFileFor(root.artFetchedUrl), root.artFetchedUrl]
    onStarted: root.artRunUrl = root.artFetchedUrl
    onExited: function (exitCode) {
      if (exitCode !== 0 || root.artRunUrl !== root.artUrl) return
      root.artSource = ""
      root.artSource = "file://" + root.artCacheFileFor(root.artRunUrl)
    }
  }

  // the cover's own colour (scripts/art-accent.nu, once per image content), "" when it has none or none is known yet
  property string artPicked: ""
  readonly property string artPath: root.artSource.startsWith("file://") ? root.pathFromUrl(root.artSource) : ""
  // the file the running or last pick was for: a pick runs to its end, then the next starts if the art moved on
  property string artPickedPath: ""

  function pathFromUrl(url) {
    console.assert(url.length > "file://".length, "pathFromUrl: a url without a path")
    console.assert(url.startsWith("file://"), "pathFromUrl: no file's url", url)
    try { return decodeURIComponent(url.slice("file://".length)) } catch (e) { return url.slice("file://".length) }
  }

  function pickAccent() {
    if (accentProc.running || !root.artPath || root.artPickedPath === root.artPath) return
    root.artPickedPath = root.artPath
    console.assert(root.artPicked === "", "pickAccent: the last cover's colour is still up", root.artPicked)
    console.assert(root.artPath.startsWith("/"), "pickAccent: the cover's path is relative", root.artPath)
    console.assert(accentProc.command[1] === root.artPath,
      "pickAccent: would read another cover", accentProc.command[1])
    accentProc.running = true
  }

  onArtPathChanged: {
    root.artPicked = ""
    root.artPickedPath = ""
    pickAccent()
  }

  Process {
    id: accentProc
    command: [Paths.script("art-accent.nu"), root.artPickedPath]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (root.artPickedPath === root.artPath) root.artPicked = text.trim()
    }
    onExited: root.pickAccent()
  }

  // null while nothing plays or the art has no colour, so a surface binds `MediaState.artAccent ?? Colors.accent`
  readonly property var artAccent: {
    if (!root.playing || !root.artPicked) return null
    var bg = Colors.background
    var out = Palette.readableOn([bg.r, bg.g, bg.b], Palette.hexToRgb(root.artPicked), Theme.values.accentContrast)
    return Qt.rgba(out[0], out[1], out[2], 1)
  }
  readonly property var artAccentText: root.playing && root.artPicked ? Colors.textFor(Qt.color(root.artPicked)) : null

  // what the Media widget, its panel and its spectrum draw with: the art's accent, else the theme's
  property color accent: root.artAccent ?? Colors.accent
  property color accentText: root.artAccentText ?? Colors.accentText
  Behavior on accent { ColorAnimation { duration: Style.motion.base; easing.type: Style.motion.fastEasing } }
  Behavior on accentText { ColorAnimation { duration: Style.motion.base; easing.type: Style.motion.fastEasing } }

  // each returns {icon, title} as json for the OSD, empty when no player can take the action, so the caller falls back
  function act(can: string, icon: string, action: var): string {
    console.assert(can.startsWith("can"), "act: no capability of a player", can)
    console.assert(typeof action === "function", "act: nothing to do for", can)
    console.assert(icon !== "", "act: no icon for", can)
    var p = root.player
    console.assert(!p || typeof p[can] === "boolean", "act: a player does not say whether it", can)
    console.assert(!p || root.players.includes(p), "act: acts on a player that is gone", can)
    if (!p || !p[can]) return ""
    var title = p.trackTitle || p.identity || ""
    action(p)
    return JSON.stringify({ icon: icon, title: title })
  }

  IpcHandler {
    target: "media"

    function playPause(): string {
      console.assert(!root.playing || root.player !== null, "playPause: plays without a player")
      return root.act("canTogglePlaying", root.playing ? "media-pause" : "media-play", p => p.togglePlaying())
    }
    function next(): string { return root.act("canGoNext", "media-next", p => p.next()) }
    function previous(): string { return root.act("canGoPrevious", "media-previous", p => p.previous()) }
    function stop(): string { return root.act("canControl", "media-stop", p => p.stop()) }
  }
}
