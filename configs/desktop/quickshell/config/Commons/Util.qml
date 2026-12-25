pragma Singleton
import Quickshell
import Quickshell.Hyprland
import QtQuick

QtObject {
  function fileUrl(path) {
    console.assert(!String(path).startsWith("file://"), "fileUrl: already a url", path)
    if (!path) return ""
    const url = "file://" + String(path).split("/").map(encodeURIComponent).join("/")
    console.assert(!/[#? ]/.test(url), "fileUrl: a character that cuts a url", url)
    return url
  }

  // a non-numeric opacity reads as 0
  function alpha(c, opacity) {
    console.assert(opacity === null || typeof opacity !== "object", "alpha: a colour in the opacity's place", opacity)
    var a = isFinite(Number(opacity)) ? Math.max(0, Math.min(1, Number(opacity))) : 0
    if (!c) return Qt.rgba(0, 0, 0, a)
    if (typeof c === "string") c = Qt.color(c)
    console.assert(c.a !== undefined, "alpha: no colour", c)
    return Qt.rgba(c.r, c.g, c.b, a)
  }

  // a list that crossed a var signal or property arrives as a sequence, for which Array.isArray is false
  function isList(value) {
    const list = Array.isArray(value)
      || (value !== null && typeof value === "object" && typeof value.length === "number" && typeof value.map === "function")
    console.assert(!list || typeof value !== "string", "isList: text reads as a list", value)
    return list
  }

  function isPlainObject(value) {
    const plain = value !== null && typeof value === "object" && !isList(value)
    console.assert(!plain || !Array.isArray(value), "isPlainObject: a list reads as an object")
    return plain
  }

  // a JSON object from text, {} for empty, invalid or non-object text
  function parseObject(text) {
    console.assert(text === null || typeof text !== "object", "parseObject: already parsed")
    var parsed
    try { parsed = JSON.parse(String(text || "").trim() || "{}") } catch (e) { return ({}) }
    const object = isPlainObject(parsed) ? parsed : ({})
    console.assert(!Array.isArray(object), "parseObject: a list reads as an object")
    return object
  }

  function rearmWatch(view) {
    console.assert(!view || view.watchChanges !== undefined, "rearmWatch: nothing that watches a file", view)
    if (!view) return
    Qt.callLater(function () {
      view.watchChanges = false
      view.watchChanges = true
      console.assert(view.watchChanges, "rearmWatch: the watch stayed off", view.path)
    })
  }

  function mapSet(map, key, value) {
    console.assert(key !== undefined, "mapSet: no key for", value)
    var next = Object.assign({}, map)
    next[String(key)] = value
    console.assert(next !== map, "mapSet: changed the map it was given")
    console.assert(!map || Object.keys(next).length <= Object.keys(map).length + 1,
      "mapSet: more than one key came", key)
    return next
  }

  function mapWithout(map, key) {
    console.assert(key !== undefined, "mapWithout: no key")
    var next = Object.assign({}, map)
    delete next[String(key)]
    console.assert(next !== map, "mapWithout: changed the map it was given")
    console.assert(!map || Object.keys(next).length >= Object.keys(map).length - 1,
      "mapWithout: more than one key went", key)
    console.assert(!(String(key) in next), "mapWithout: the key stayed", key)
    return next
  }

  function clock(seconds) {
    console.assert(seconds === undefined || typeof seconds === "number", "clock: takes seconds, not", seconds)
    var total = isFinite(seconds) ? Math.max(0, Math.floor(seconds)) : 0
    var h = Math.floor(total / 3600)
    var m = Math.floor(total % 3600 / 60)
    var ss = String(total % 60).padStart(2, "0")
    const text = h > 0 ? h + ":" + String(m).padStart(2, "0") + ":" + ss : m + ":" + ss
    console.assert(/^\d+(:\d\d){1,2}$/.test(text), "clock: no clock reading", seconds, text)
    return text
  }

  function span(minutes) {
    console.assert(typeof minutes !== "object" || minutes === null, "span: takes minutes, not a date", minutes)
    var m = Math.max(0, Math.round(Number(minutes) || 0))
    if (m < 60) return m + "m"
    if (m < 2880) return Math.floor(m / 60) + "h"
    return Math.floor(m / 1440) + "d"
  }

  function ago(minutes) {
    console.assert(minutes !== undefined, "ago: no reading")
    const text = span(minutes) + " ago"
    console.assert(!text.startsWith("-"), "ago: a time to come reads as past", text)
    return text
  }

  function count(n, noun) {
    console.assert(isFinite(Number(n)), "count: no count of", noun, n)
    console.assert(!(Number(n) < 0), "count: a negative count of", noun, n)
    console.assert(!noun.endsWith("s"), "count: takes the singular, not", noun)
    return n + " " + noun + (Number(n) === 1 ? "" : "s")
  }

  readonly property real bytesPerMib: 1024 * 1024
  readonly property real bytesPerGib: bytesPerMib * 1024
  readonly property var byteSuffixes: ["B", "K", "M", "G", "T"]
  readonly property int byteSuffixDecimalsFrom: 3
  // below this a smaller unit keeps its decimal too (1.5M, not 2M)
  readonly property int byteWholeFrom: 10

  function byteExponent(bytes) {
    var exponent = 0
    for (let v = Math.max(0, Number(bytes) || 0); v >= 1024 && exponent < byteSuffixes.length - 1; v /= 1024) exponent++
    console.assert(exponent > 0 || !(bytes >= 1024), "byteExponent: a larger unit fits", bytes)
    console.assert(byteSuffixes[exponent] !== undefined, "byteExponent: no suffix for", bytes)
    return exponent
  }

  // the shell's one size form: binary units under the one-letter suffix free -h and the lock screen use (340K, 29.5G)
  function bytes(bytes) {
    var exponent = byteExponent(bytes)
    var v = Math.max(0, Number(bytes) || 0) / Math.pow(1024, exponent)
    var decimal = exponent >= byteSuffixDecimalsFrom || (exponent > 0 && v < byteWholeFrom)
    console.assert(v >= 0, "bytes: a negative size", bytes)
    const text = (decimal ? v.toFixed(1) : Math.round(v)) + byteSuffixes[exponent]
    console.assert(/^[\d.]+[BKMGT]$/.test(text), "bytes: no size", bytes, text)
    return text
  }

  // used of total in the total's unit: 29.5/60G
  function bytesOf(used, total) {
    var exponent = byteExponent(total)
    var unit = Math.pow(1024, exponent)
    console.assert(unit >= 1, "bytesOf: a unit under one byte for", total)
    const text = (Math.max(0, Number(used) || 0) / unit).toFixed(1) + "/"
      + (Math.max(0, Number(total) || 0) / unit).toFixed(0) + byteSuffixes[exponent]
    console.assert(/^[\d.]+\/\d+[BKMGT]$/.test(text), "bytesOf: no used and total", used, total, text)
    return text
  }

  readonly property string timeFormat: Qt.locale().timeFormat(Locale.ShortFormat)
  readonly property string dayFormat: Qt.locale().dateFormat(Locale.ShortFormat).replace(/\W*y+\W*/, "")

  // percent stops of level() for a cpu, gpu or memory load, the same on every widget
  readonly property var loadThresholds: [60, 80, 92]
  // percent at or below which a laptop's or phone's battery reads low, and the laptop's critical; base/tlp's
  // UPOWER_LEVELS gives UPower the same two
  readonly property int batteryLowPercent: 15
  readonly property int batteryCriticalPercent: 5

  // a reading's tint on the semantic scale: plain text below thresholds[0], then warn, severe and urgent
  function level(value, thresholds) {
    console.assert(thresholds.length === 3, "level: wants a threshold for warn, severe and urgent, not", thresholds)
    console.assert(thresholds[0] < thresholds[1], "level: severe starts before warn", thresholds)
    console.assert(thresholds[1] < thresholds[2], "level: urgent starts before severe", thresholds)
    const passed = thresholds.filter(t => value >= t).length
    return [Colors.foreground, Colors.warn, Colors.severe, Colors.urgent][passed]
  }

  function screenNamed(name) {
    console.assert(name === undefined || typeof name === "string", "screenNamed: takes a name, not", name)
    return Array.from(Quickshell.screens).find(function (s) { return String(s.name) === String(name) }) || null
  }

  function focusedScreen() {
    console.assert(!Hyprland.focusedMonitor || Hyprland.focusedMonitor.name !== "",
      "focusedScreen: the focused monitor has no name")
    return screenNamed(Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : "")
  }

  function iconSource(icon) {
    console.assert(!icon || typeof icon === "string", "iconSource: takes a name or a path, not", icon)
    var value = String(icon || "")
    if (value.length === 0) return ""
    if (value.indexOf("file://") === 0 || value.indexOf("image://") === 0) return value
    if (value.charAt(0) === "/") return fileUrl(value)
    return Quickshell.iconPath(value, true)
  }

  // a low toast as the app the shell shows through dnd (NotificationLogic.js ACTION_APP); nu: action-notify.
  // app: another name for one nobody asked for just now, so dnd holds it in history like any app's
  function actionNotify(glyph, title, body, app) {
    console.assert(typeof title === "string", "actionNotify: no title but", title)
    console.assert(title !== "", "actionNotify: an empty title over", body)
    console.assert(typeof body === "string", "actionNotify: no body under", title)
    console.assert(!glyph || glyph.length <= 2, "actionNotify: takes one glyph, not", glyph)
    Quickshell.execDetached(["notify-send", "-a", app || "quickshell-action", "-u", "low"]
      .concat(glyph ? ["-h", "string:lsck0-glyph:" + glyph] : [], ["--", title, body]))
  }

  function printable(text) {
    console.assert(text === undefined || typeof text === "string", "printable: takes a key's text, not", text)
    return !!text && text.length === 1 && text.charCodeAt(0) >= 32 && text.charCodeAt(0) !== 127
  }

  // the readline and vim chords a list takes beside the arrows: Ctrl+N or Ctrl+J down, Ctrl+P or Ctrl+K up
  function isNext(key, modifiers) {
    const next = (modifiers & Qt.ControlModifier) !== 0 && (key === Qt.Key_N || key === Qt.Key_J)
    console.assert(!next || !isPrev(key, modifiers), "isNext: one chord goes both ways", key)
    console.assert(!next || !isWordDelete(key, modifiers), "isNext: one chord moves and deletes", key)
    return next
  }
  function isPrev(key, modifiers) {
    const prev = (modifiers & Qt.ControlModifier) !== 0 && (key === Qt.Key_P || key === Qt.Key_K)
    console.assert(!prev || !isWordDelete(key, modifiers), "isPrev: one chord moves and deletes", key)
    return prev
  }

  function isWordDelete(key, modifiers) {
    console.assert(modifiers !== undefined, "isWordDelete: no modifiers beside the key", key)
    return (modifiers & Qt.ControlModifier) !== 0 && (key === Qt.Key_W || key === Qt.Key_Backspace)
  }

  function wordStart(text, position) {
    console.assert(position >= 0, "wordStart: a cursor before the text", position)
    var s = String(text || "")
    var i = Math.max(0, Math.min(position, s.length))
    while (i > 0 && /\s/.test(s.charAt(i - 1))) i--
    var word = i > 0 && /\w/.test(s.charAt(i - 1))
    while (i > 0 && !/\s/.test(s.charAt(i - 1)) && /\w/.test(s.charAt(i - 1)) === word) i--
    console.assert(i <= position, "wordStart: the word starts behind the cursor", position, i)
    console.assert(i < position || position === 0 || s === "",
      "wordStart: nothing before the cursor would go", position)
    return i
  }

  function wordDelete(text) {
    var s = String(text || "")
    const rest = s.slice(0, wordStart(s, s.length))
    console.assert(s.startsWith(rest), "wordDelete: more than the end changed", rest)
    console.assert(rest.length < s.length || s === "", "wordDelete: nothing went of", s)
    return rest
  }

  function completion(prefix, candidates) {
    console.assert(typeof prefix === "string", "completion: no text to complete", prefix)
    var hits = (candidates || []).filter(function (c) { return String(c).indexOf(prefix) === 0 })
    if (hits.length === 0) return prefix
    var out = String(hits[0])

    for (let i = 1; i < hits.length; i++) {
      let c = String(hits[i])
      let n = 0
      while (n < out.length && n < c.length && out.charAt(n) === c.charAt(n)) n++
      out = out.slice(0, n)
    }

    console.assert(out.startsWith(prefix), "completion: the typed text changed", prefix, out)
    console.assert(hits.every(hit => String(hit).startsWith(out)),
      "completion: goes past what the candidates share", out)
    return out
  }

  readonly property int historyCountMax: 60

  function historyPush(history, value) {
    var next = (history || []).slice()
    next.push(value)
    if (next.length > historyCountMax) next.shift()
    console.assert(next.length <= historyCountMax, "historyPush: the history outgrew its limit", next.length)
    console.assert(next !== history, "historyPush: changed the history it was given")
    return next
  }
}
