pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Services.Pipewire

Singleton {
  readonly property string eqName: "eq"
  readonly property string peakMonitorName: "quickshell"
  readonly property string loopbackPrefix: "app."
  readonly property string loopbackOutSuffix: ".out"
  readonly property var obsNamePattern: /^OBS(:|$)/
  // speech-dispatcher keeps a silent dummy stream open: it plays nothing a fader could change
  readonly property var silentStreamPattern: /^speech-dispatcher/
  // OBS's playback streams are its monitoring, one per monitored input: OBS's own faders and the listen toggle own them
  readonly property string obsAppName: "OBS Studio"

  readonly property real floorDb: -60
  readonly property real volumeStep: 0.05

  readonly property var nodes: Pipewire.nodes.values // qmllint disable missing-property
  readonly property var linkGroups: Pipewire.linkGroups.values // qmllint disable missing-property

  function isChain(node) {
    const chain = !!node && (node.name === eqName || node.name === eqName + ".out")
    console.assert(!chain || !node.name.startsWith(loopbackPrefix),
      "isChain: the equalizer reads as an app's loopback", node && node.name)
    return chain
  }
  function isObs(node) {
    const obs = !!node && obsNamePattern.test(node.name)
    console.assert(!obs || node.name !== peakMonitorName, "isObs: the shell's own meter reads as OBS")
    return obs
  }
  function isPeakMonitor(node) {
    console.assert(!node || typeof node.name === "string",
      "isPeakMonitor: no pipewire node, its name is", node && node.name)
    return !!node && node.name === peakMonitorName
  }
  function isLoopback(node) {
    console.assert(!node || typeof node.name === "string",
      "isLoopback: no pipewire node, its name is", node && node.name)
    const loopback = !!node && node.name.startsWith(loopbackPrefix)
    console.assert(!loopback || node.name !== eqName, "isLoopback: the equalizer reads as an app's loopback")
    return loopback
  }
  function isLoopbackSink(node) {
    const sink = isLoopback(node) && !node.isStream
    console.assert(!sink || node.isSink, "isLoopbackSink: an app's loopback that takes no sound", node && node.name)
    return sink
  }

  function isSilentStream(node) {
    console.assert(!!node, "isSilentStream: no node")
    console.assert(node.isStream, "isSilentStream: asked of a device", node.name)
    return silentStreamPattern.test(String((node.properties || {})["application.name"] || "")) || silentStreamPattern.test(node.name)
  }

  readonly property var sinks: nodes.filter(n => n.audio && n.isSink && !n.isStream && !isChain(n) && !isLoopback(n))
  readonly property var sources: nodes.filter(n => n.audio && !n.isSink && !n.isStream)
  readonly property var loopbackOuts: nodes.filter(n => n.audio && n.isStream && isLoopback(n))

  readonly property var appStreams: {
    var seen = []
    return nodes.filter(n => {
      if (!n.audio || !n.isSink || !n.isStream || isChain(n) || isLoopback(n) || isSilentStream(n)) return false
      if ((n.properties || {})["application.name"] === obsAppName) return false
      var out = loopbackOutOf(n)
      if (!out) return true
      if (seen.indexOf(out) >= 0) return false
      seen.push(out)
      return true
    })
  }

  readonly property var eq: nodes.find(n => n.name === eqName) || null
  readonly property var eqOut: nodes.find(n => n.name === eqName + ".out") || null

  function targetsOf(node) {
    var out = []
    for (let i = 0; i < linkGroups.length; i++)
      if (linkGroups[i].source === node && linkGroups[i].target) out.push(linkGroups[i].target)
    console.assert(out.length <= linkGroups.length, "targetsOf: more targets than links", out.length, linkGroups.length)
    console.assert(out.every(target => !!target), "targetsOf: a link without a target got through")
    return out
  }

  function loopbackOutOf(stream) {
    var sink = targetsOf(stream).find(t => isLoopbackSink(t))
    if (!sink) return null
    var name = sink.name + loopbackOutSuffix
    console.assert(sink.name !== loopbackPrefix, "loopbackOutOf: a loopback without an app's name")
    console.assert(!sink.isStream, "loopbackOutOf: the loopback's sink is a stream", sink.name)
    const output = loopbackOuts.find(n => n.name === name) || null
    console.assert(output !== sink, "loopbackOutOf: a loopback's two halves are one node", name)
    return output
  }

  function levelOf(stream) {
    console.assert(!!stream, "levelOf: no stream")
    console.assert(stream.isStream, "levelOf: asked of a device", stream.name)
    const node = loopbackOutOf(stream) || stream
    console.assert(node.isStream, "levelOf: the fader would move a device", node.name)
    return node
  }

  function sinkOf(node) {
    console.assert(eq === null || eq !== eqOut,
      "sinkOf: the equalizer's two halves are one node, the walk would never end")
    var targets = targetsOf(node)

    for (let i = 0; i < targets.length; i++) {
      if (targets[i].isStream) continue
      if (targets[i] === eq) return sinkOf(eqOut)
      if (isLoopbackSink(targets[i])) return sinkOf(loopbackOutOf(node))
      console.assert(!targets[i].isStream, "sinkOf: a stream passes for a device", targets[i].name)
      return targets[i]
    }

    return null
  }

  readonly property var micListeners: {
    var streams = targetsOf(Pipewire.defaultAudioSource).filter(t => t.isStream && !isPeakMonitor(t))
    var names = []
    var out = []

    for (let i = 0; i < streams.length; i++) {
      let name = appName(streams[i])
      if (names.indexOf(name) >= 0) continue
      names.push(name)
      out.push(streams[i])
    }

    return out
  }

  function appEntry(node) {
    console.assert(!!node, "appEntry: no node")
    var p = node.properties || {}
    var keys = [p["application.process.binary"], p["application.name"], node.name]

    for (let i = 0; i < keys.length; i++) {
      if (!keys[i]) continue
      console.assert(String(keys[i]) !== "", "appEntry: looks up an empty name for", node.name)
      let entry = DesktopEntries.heuristicLookup(String(keys[i]))
      if (entry) return entry
    }

    return null
  }

  function appName(node) {
    console.assert(!node || typeof node.name === "string", "appName: no pipewire node, its name is", node && node.name)
    if (!node) return ""
    if (isObs(node)) return "OBS"
    var entry = appEntry(node)
    if (entry) return entry.name
    var p = node.properties || {}

    return p["application.name"] || node.nickname || node.description || node.name
  }

  function appIcon(node) {
    console.assert(!!node, "appIcon: no node")
    var p = node.properties || {}
    var entry = appEntry(node)
    var name = p["application.icon_name"] || (entry ? entry.icon : "") || "audio-x-generic"
    const path = Quickshell.iconPath(name, "audio-x-generic")
    console.assert(name.length > 0, "appIcon: no icon name for", node.name)
    console.assert(path.length > 0, "appIcon: no icon, not even the fallback, for", node.name)
    return path
  }

  function deviceName(node) {
    if (!node) return "--"
    console.assert(!node.isStream, "deviceName: asked of a stream", node.name)
    return (node.nickname || node.description || node.name).replace(/ (Analog|Digital) (Stereo|Mono|Surround.*)$/, "")
  }

  function db(cubic) {
    console.assert(!(cubic < 0), "db: a negative volume", cubic)
    const level = cubic > 0 ? 60 * Math.log(cubic) / Math.LN10 : -Infinity
    console.assert(!(level > 0) || cubic > 1, "db: a volume of at most 1 reads as amplified", cubic, level)
    console.assert(cubic !== 1 || level === 0, "db: full scale is not 0 dB but", level)
    return level
  }

  function dbText(cubic) {
    console.assert(floorDb < 0, "dbText: the floor lies above full scale", floorDb)
    var d = db(cubic)
    if (d <= floorDb) return "-inf"
    console.assert(isFinite(d), "dbText: no level for volume", cubic)
    console.assert(cubic > 0, "dbText: silence reads as a level", d)
    return (d > 0 ? "+" : "") + d.toFixed(1)
  }

  // a volume as the bar tooltip, the faders and the OSD read it: 45% -20.8 dB
  function levelText(cubic) {
    console.assert(!(cubic < 0), "levelText: a negative volume", cubic)
    const text = Math.round(cubic * 100) + "% " + dbText(cubic) + " dB"
    console.assert(text.endsWith(" dB"), "levelText: the text lost its unit", text)
    return text
  }
  function meterPosition(peak) {
    console.assert(!(peak < 0), "meterPosition: a negative peak", peak)
    const position = Math.max(0, Math.min(1, 1 - db(peak) / floorDb))
    console.assert(peak !== 0 || position === 0, "meterPosition: silence moves the meter to", position)
    console.assert(!(peak >= 1) || position === 1, "meterPosition: full scale leaves the meter at", position)
    return position
  }

  function volumeIcon(volume, muted) {
    console.assert(typeof muted === "boolean", "volumeIcon: muted is no boolean but", muted)
    if (muted) return "\u{f075f}"
    if (volume > 0.66) return "\u{f057e}"
    if (volume > 0) return "\u{f0580}"
    return "\u{f057f}"
  }

  function nudge(node, delta) {
    if (!node || !node.audio || delta === 0) return
    console.assert(isFinite(delta), "nudge: the wheel moved by", delta)
    console.assert(volumeStep < 1, "nudge: one step spans the whole fader", volumeStep)
    node.audio.volume = Math.max(0, Math.min(1, node.audio.volume + (delta > 0 ? volumeStep : -volumeStep)))
  }

  function route(stream, target) {
    if (!stream) return
    console.assert(!target || !target.isStream, "route: the target is a stream", target && target.name)
    console.assert(!target || target.name !== "", "route: the target has no name")
    var node = levelOf(stream)
    console.assert(node !== target, "route: a stream sent into itself", node.name)
    console.assert(node.id > 0, "route: no pipewire id for", node.name)
    var serial = target && target.properties ? target.properties["object.serial"] : undefined
    if (target && serial !== undefined)
      Quickshell.execDetached(["pw-metadata", String(node.id), "target.object", String(serial), "Spa:Id"])
    else if (target) Quickshell.execDetached(["pw-metadata", String(node.id), "target.object", target.name])
    else Quickshell.execDetached(["pw-metadata", "-d", String(node.id), "target.object"])
  }
}
