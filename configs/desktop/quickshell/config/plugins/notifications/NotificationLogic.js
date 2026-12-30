.pragma library

var URGENCY_NORMAL = 1
var URGENCY_CRITICAL = 2

function isChromiumDerived(app, appIcon) {
  return /chrom|brave|vivaldi|microsoft-edge|opera/.test((String(app || "") + "\n" + String(appIcon || "")).toLowerCase())
}

// where an <img> StyledText would fetch begins
var IMAGE_TAG = /<[^A-Za-z0-9>]*img(?![A-Za-z0-9])/i
// what a line breaks after stays with what follows it
var WORD_JOINER = "\u2060"

// until stable: one pass would let a nested tag rebuild an <img> that StyledText then fetches
function stripImageTags(text) {
  console.assert(typeof text === "string", "stripImageTags: the body is no text", typeof text)
  var prev
  do {
    prev = text
    text = text.replace(/<[^A-Za-z0-9>]*img(?![A-Za-z0-9])[^>]*(?:>|$)/gi, "")
  } while (text !== prev)
  console.assert(!IMAGE_TAG.test(text), "stripImageTags: an image tag is left", text.length)
  return text
}

// sanitizeBody's text as StyledText
// one line break per paragraph: a blank line wastes one of the card's few body lines and ends the elided preview
function styledBody(sanitized) {
  console.assert(!IMAGE_TAG.test(String(sanitized || "")), "styledBody: the body was not sanitized")
  var styled = joinHyphens(String(sanitized || "").trim().replace(/[ \t]*(?:\r\n|\r|\n)\s*/g, "<br/>"))
  console.assert(!/[\r\n]/.test(styled), "styledBody: a raw line break is left", styled.length)
  console.assert(!IMAGE_TAG.test(styled), "styledBody: joining the lines built an image tag", styled.length)
  return styled
}

// a word joiner after each hyphen outside a tag: the line breaker would split a unit name or a command flag there
function joinHyphens(text) {
  var joined = String(text || "").replace(/(<[^>]*>)|-/g, function (match, tag) { return tag ? tag : "-" + WORD_JOINER })
  console.assert(joined.length >= String(text || "").length, "joinHyphens: joining lost text", joined.length)
  console.assert(joined.replace(/<[^>]*>/g, "").split("-").every(function (part, i) { return i === 0 || part.charAt(0) === WORD_JOINER }),
    "joinHyphens: a hyphen can still break")
  return joined
}

function sanitizeBody(body, app, appIcon) {
  var text = stripImageTags(String(body || ""))
  if (!isChromiumDerived(app, appIcon)) return text

  var bare = text
    .replace(/^\s*<a\b[^>]*>\s*(?:https?:\/\/|www\.)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?::\d+)?(?:\/[^<\s]*)?\s*<\/a>\s*/i, "")
    .replace(/^\s*(?:https?:\/\/|www\.)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?::\d+)?(?:\/\S*)?\s+/i, "")
  console.assert(!IMAGE_TAG.test(bare), "sanitizeBody: cutting the site's link built an image tag", bare.length)
  console.assert(text.slice(text.length - bare.length) === bare, "sanitizeBody: more than the leading link is gone", bare.length)
  return bare
}

function summaryStartsWithGlyph(summary) {
  console.assert(typeof summary === "string", "summaryStartsWithGlyph: the summary is no text", typeof summary)
  return /^\s*(?:[\uD800-\uDBFF][\uDC00-\uDFFF]|\S) {2}/.test(String(summary || ""))
}

var ACTION_APP = "quickshell-action"
// alert.nu's fallback when the alert card cannot be summoned: kept in history, through dnd like the card itself
var ALERT_APP = "alert"
// toggles/lib.nu's toasts: a failure passes dnd into history; a success is dropped under dnd, unlogged once shown
var TOGGLES_APP = "toggles"
// whose critical toasts pass dnd: bare notify-send, the two above, the machine's failure alarms (units, dot runs), the
// laptop battery (Commons/Battery.qml)
var DND_CRITICAL_APPS = ["notify-send", ALERT_APP, TOGGLES_APP, "oomd", "systemd", "dotfiles", "Battery"]

// what keeps dnd on beside my own wish, by its key in settings.json
var DND_HOLDS = ["dndByObs", "dndByShare", "dndByFocus"]

function dndHeld(state) {
  console.assert(state !== null && typeof state === "object", "dndHeld: no settings to read", typeof state)
  console.assert(DND_HOLDS.every(function (hold) { return typeof state[hold] !== "string" }), "dndHeld: a hold saved as text never counts")
  return DND_HOLDS.some(function (hold) { return state[hold] === true })
}

// whether I asked for dnd myself; a file from before dndOwn has it on with no hold beside it
function dndIsOwn(state) {
  console.assert(typeof state.dnd !== "string", "dndIsOwn: dnd saved as text reads as off", state.dnd)
  console.assert(typeof state.dndOwn !== "string", "dndIsOwn: my own wish saved as text reads as none", state.dndOwn)
  return state.dndOwn === true || (state.dnd === true && !dndHeld(state))
}

// the dnd settings once `changes` (my own wish, its end or a hold) are in: on while I want it or anything holds it
function dndAfter(state, changes) {
  var next = { dndOwn: dndIsOwn(state), dndUntilMs: state.dndUntilMs || 0 }
  DND_HOLDS.forEach(function (hold) { next[hold] = state[hold] === true })
  console.assert(Object.keys(changes).every(function (key) { return key in next }), "dndAfter: a change nothing reads", JSON.stringify(changes))
  Object.assign(next, changes)
  if (!next.dndOwn) next.dndUntilMs = 0
  next.dnd = next.dndOwn || dndHeld(next)
  console.assert(dndIsOwn(next) === next.dndOwn, "dndAfter: the next change takes a hold for my own wish", JSON.stringify(next))
  return next
}

// what an ipc caller means by on or off, null for any other word
function switchWord(value) {
  console.assert(value !== undefined && value !== null, "switchWord: a call without its argument", value)
  console.assert(typeof value !== "object", "switchWord: an object is no word", typeof value)
  var word = String(value).toLowerCase()
  if (["true", "1", "on", "yes"].indexOf(word) >= 0) return true
  return ["false", "0", "off", "no"].indexOf(word) >= 0 ? false : null
}

function shouldBypassDnd(notification) {
  console.assert(DND_CRITICAL_APPS.indexOf(ACTION_APP) < 0, "shouldBypassDnd: an app that passes at any urgency needs no row here", ACTION_APP)
  var appName = String((notification && notification.appName) || "")
  return appName === ACTION_APP
    || (DND_CRITICAL_APPS.indexOf(appName) >= 0 && notification.urgency === URGENCY_CRITICAL)
}

function isEphemeralApp(appName) {
  console.assert(typeof appName === "string", "isEphemeralApp: the app name is no text", typeof appName)
  return appName === "notify-send" || appName === ACTION_APP || appName === TOGGLES_APP
}

// whether a shown toast's file moves to history when it closes, rather than being deleted
function archivesOnClose(row) {
  if (row && row.transient) return false
  var archives = !(row && row.app === TOGGLES_APP && row.urgency !== URGENCY_CRITICAL)
  console.assert(!archives || !row || !row.transient, "archivesOnClose: a transient toast goes to disk", row && row.id)
  console.assert(archives || row.transient || !DND_CRITICAL_APPS.some(function (app) { return app === row.app && row.urgency === URGENCY_CRITICAL }),
    "archivesOnClose: a critical failure is deleted", row && row.app)
  return archives
}

function stringHint(hints, name) {
  console.assert(name.indexOf("lsck0-") === 0, "stringHint: not one of the shell's own hints", name)
  try {
    var value = hints ? hints[name] : undefined
    if (value !== undefined && value !== null) return String(value)
  } catch (e) {
  }
  return ""
}

function parseExecArgv(value) {
  var parsed
  try {
    parsed = JSON.parse(String(value || ""))
  } catch (e) {
    return null
  }
  if (!Array.isArray(parsed) || parsed.length !== 2 || parsed[0] !== "xdg-open") return null
  if (typeof parsed[1] !== "string" || !/^https:\/\/[^\s\x00-\x1f\x7f]+$/.test(parsed[1])) return null
  console.assert(parsed.length === 2, "parseExecArgv: more than the opener and its link", parsed.length)
  return parsed
}

function nonNegative(value) {
  var n = Number(value || 0)
  var duration = isFinite(n) && n > 0 ? n : 0
  console.assert(duration >= 0, "nonNegative: a negative duration", duration)
  console.assert(isFinite(duration), "nonNegative: a duration without an end", duration)
  return duration
}

var DEFAULT_APP_NAMES = ["notify-send"]

function legacyIcon(icon) {
  var name = String(icon || "").replace(/^gtk-dialog-(info|warning|error|question)$/, "dialog-$1")
  console.assert(!/^gtk-dialog-(info|warning|error|question)$/.test(name), "legacyIcon: still the GTK 2 name", name)
  return name
}

function snapshotOf(notification, timestamp, entryName, entryIcon) {
  console.assert(timestamp > 0, "snapshotOf: the time it was sent is no time", timestamp)
  var n = notification || {}
  var id = n.id || 0
  var named = n.appName && DEFAULT_APP_NAMES.indexOf(n.appName) < 0 ? n.appName : ""
  var snapshot = {
    id: id,
    originalId: id,
    app: named || entryName || n.desktopEntry || n.appName || "",
    appIcon: legacyIcon(n.appIcon) || entryIcon || "",
    summary: String(n.summary || ""),
    body: n.body || "",
    image: n.image || "",
    glyph: stringHint(n.hints, "lsck0-glyph"),
    execArgv: stringHint(n.hints, "lsck0-exec-argv"),
    urgency: n.urgency,
    expireTimeout: nonNegative(n.expireTimeout),
    timestamp: timestamp,
    // transient hint: never written to disk, so a restart shows it only if its sender sends it again
    transient: !!(n.hints && n.hints["transient"])
  }
  console.assert(POPUP_ROLES.every(function (role) { return role in snapshot }), "snapshotOf: a card role is missing", Object.keys(snapshot))
  console.assert(HISTORY_TEXT_ROLES.every(function (role) { return snapshot[role] !== undefined }),
    "snapshotOf: a text role is undefined", Object.keys(snapshot))
  return snapshot
}

// mark-read is noise; reply needs the app anyway, and clicking the toast opens the app there
var HIDDEN_ACTION_IDS = ["mail-mark-read", "mark", "mark-read", "mark_read", "inline-reply", "reply"]

function isHiddenAction(identifier, text) {
  console.assert(HIDDEN_ACTION_IDS.every(function (hidden) { return hidden === hidden.toLowerCase() }),
    "isHiddenAction: an id in upper case never matches")
  var id = String(identifier || "").toLowerCase()
  return HIDDEN_ACTION_IDS.indexOf(id) >= 0 || /^\s*(?:mark (?:as )?read|reply)\s*$/i.test(String(text || ""))
}

var POPUP_ROLES = ["app", "appIcon", "summary", "body", "image", "glyph", "execArgv", "urgency", "expireTimeout"]

function popupRowChanged(row, updated) {
  console.assert(row.originalId === updated.originalId, "popupRowChanged: the update is another notification's", updated.originalId)
  console.assert(row.timestamp === updated.timestamp, "popupRowChanged: the update names another file", updated.timestamp)
  console.assert(POPUP_ROLES.every(function (role) { return role in updated }), "popupRowChanged: the update lacks a card role", Object.keys(updated))
  return POPUP_ROLES.some(function(role) { return row[role] !== updated[role] })
}

// toasts at once: the older groups fold into the column's "+N" row, which opens the history panel
var TOAST_COUNT_MAX = 5

// Per popup row, newest first, the size of the toast it draws: its group's count on the group's first row, 0 on a row
// folded under it or past the cap. A row folds under the shown one above of its app; a critical one is a toast of its
// own and stays past the cap. hidden counts the rows past the cap.
function toastLayout(rows, countMax) {
  console.assert(countMax > 0, "toastLayout: no room for a toast", countMax)
  var sizes = []
  var hidden = 0
  var shown = 0
  var leader = -1
  for (var i = 0; i < rows.length; i++) {
    var row = rows[i] || {}
    var app = String(row.app || "")
    var critical = row.urgency === URGENCY_CRITICAL
    var above = i > 0 ? rows[i - 1] || {} : {}
    if (!critical && app !== "" && leader >= 0 && above.urgency !== URGENCY_CRITICAL && String(above.app || "") === app) {
      sizes.push(0)
      sizes[leader]++
    } else if (critical || shown < countMax) {
      if (!critical) shown++
      sizes.push(1)
      leader = i
    } else {
      sizes.push(0)
      hidden++
      leader = -1
    }
  }
  console.assert(sizes.length === rows.length, "toastLayout: a row without its size", sizes.length)
  console.assert(rows.length === 0 || sizes[0] > 0, "toastLayout: the newest toast is not drawn", sizes[0])
  console.assert(sizes.reduce(function (sum, size) { return sum + size }, hidden) === rows.length,
    "toastLayout: a row is neither shown, folded nor hidden", sizes)
  console.assert(shown <= countMax, "toastLayout: more toasts than the column holds", shown)
  console.assert(hidden === 0 || shown === countMax, "toastLayout: a row hides while there is room", hidden)
  return { sizes: sizes, hidden: hidden }
}

// image-path reaches Notification.image through the icon provider, which draws a missing file or icon as a
// checkerboard: the path or icon name behind such a url, else ""
var ICON_PROVIDER_URL = "image://icon/"

function iconProviderTarget(image) {
  var s = String(image || "")
  var target = s.indexOf(ICON_PROVIDER_URL) === 0 ? s.slice(ICON_PROVIDER_URL.length) : ""
  console.assert(target.indexOf(ICON_PROVIDER_URL) !== 0, "iconProviderTarget: the provider names itself", target.length)
  return target
}

function replacementSnapshot(notification, originalId, timestamp, entryName, entryIcon) {
  var updated = snapshotOf(notification, timestamp, entryName, entryIcon)
  updated.id = originalId
  updated.originalId = originalId
  console.assert(updated.timestamp === timestamp, "replacementSnapshot: the update names another file", updated.timestamp)
  return updated
}

var HISTORY_TEXT_ROLES = ["app", "appIcon", "summary", "body", "image", "glyph", "execArgv"]

function historyEntry(value) {
  var e = value || {}
  var entry = {
    id: e.id || 0,
    originalId: e.originalId || e.id || 0,
    urgency: typeof e.urgency === "number" ? e.urgency : URGENCY_NORMAL,
    expireTimeout: 0,
    timestamp: e.timestamp || 0,
    transient: !!e.transient
  }
  HISTORY_TEXT_ROLES.forEach(function (role) { entry[role] = e[role] || "" })
  console.assert(POPUP_ROLES.every(function (role) { return entry[role] !== undefined }), "historyEntry: a card role is missing", Object.keys(entry))
  console.assert(!("deadline" in entry), "historyEntry: a history entry never expires", entry.deadline)
  return entry
}

function popupEntry(value) {
  var entry = historyEntry(value)
  entry.expireTimeout = nonNegative((value || {}).expireTimeout)
  var deadline = nonNegative((value || {}).deadline)
  if (deadline > 0) entry.deadline = deadline
  console.assert(entry.expireTimeout >= 0, "popupEntry: a negative timeout", entry.expireTimeout)
  console.assert(!("deadline" in entry) || entry.deadline > 0, "popupEntry: a deadline that is no time", entry.deadline)
  return entry
}

function imageStem(entry) {
  var e = entry || {}
  var stem = String(e.timestamp || 0) + "-" + String(e.originalId || 0)
  console.assert(stem.indexOf("/") < 0, "imageStem: the file would leave its dir", stem)
  console.assert(stem.indexOf("-") > 0, "imageStem: the stem lacks its time", stem)
  return stem
}

function popupFileName(entry) {
  var name = imageStem(entry) + ".json"
  console.assert(name.indexOf("undefined") < 0, "popupFileName: an id or time is missing", name)
  console.assert(name.charAt(0) !== ".", "popupFileName: a hidden file no glob reads", name)
  return name
}

var PERSISTED_IMAGE_ROLES = ["appIcon", "image"]

function localImageFile(value) {
  var s = String(value || "")
  if (s.indexOf("file://") === 0) {
    s = s.slice(7)
    try { s = decodeURIComponent(s) } catch (e) {}
  }
  return s.charAt(0) === "/" ? s : ""
}

// a sender may name any path: only one under these dirs is copied into the shell's state, and the copy script keeps it
// only when its content is an image
function imageSourceDirs(home, runtimeDir) {
  console.assert(home.charAt(0) === "/", "imageSourceDirs: the home is not absolute, so any path could match", home)
  console.assert(runtimeDir.charAt(0) === "/", "imageSourceDirs: the runtime dir is not absolute", runtimeDir)
  console.assert(home.length > 1, "imageSourceDirs: the home is the root dir", home)
  var dirs = ["/tmp/", "/var/tmp/", "/dev/shm/", "/usr/share/", "/opt/", "/var/lib/flatpak/exports/share/", runtimeDir + "/",
    home + "/.cache/", home + "/.local/share/", home + "/pictures/"]
  console.assert(dirs.every(function (dir) { return dir.split("/").length >= 3 }), "imageSourceDirs: the root dir lets every path in", dirs)
  console.assert(dirs.indexOf(home + "/") < 0, "imageSourceDirs: the whole home, private keys included, is open", dirs)
  return dirs
}

function imageSourceAllowed(path, sourceDirs) {
  console.assert(path.charAt(0) === "/", "imageSourceAllowed: the path is not absolute", path.length)
  console.assert((sourceDirs || []).every(function (dir) { return dir.slice(-1) === "/" }),
    "imageSourceAllowed: a dir without its slash also names its siblings")
  if (path.split("/").indexOf("..") >= 0) return false
  return (sourceDirs || []).some(function(dir) { return path.indexOf(dir) === 0 })
}

function persistablePopup(entry, imagesDir, sourceDirs) {
  console.assert(String(imagesDir || "").charAt(0) === "/", "persistablePopup: the images dir is not absolute", imagesDir)
  console.assert(String(imagesDir || "").slice(-1) === "/", "persistablePopup: the images dir lacks its slash", imagesDir)
  var out = Object.assign({}, entry)
  var copies = []
  for (var i = 0; i < PERSISTED_IMAGE_ROLES.length; i++) {
    var role = PERSISTED_IMAGE_ROLES[i]
    var value = String(out[role] || "")
    if (!value) continue
    var source = localImageFile(value)
    var own = String(imagesDir || "") + imageStem(out) + "-"
    var copy = own + role
    // already this entry's own file: the earlier copy, or the png materializeImage grabbed from an image:// url
    if (source.indexOf(own) === 0 && source.split("/").indexOf("..") < 0) {
      out[role] = "file://" + source
    } else if (source && imageSourceAllowed(source, sourceDirs)) {
      copies.push({ from: source, to: copy })
      out[role] = "file://" + copy
    } else if (source || value.indexOf("image://") === 0) {
      out[role] = ""
    }
  }
  console.assert(copies.length <= PERSISTED_IMAGE_ROLES.length, "persistablePopup: more copies than image roles", copies.length)
  console.assert(copies.every(function (copy) { return copy.to.indexOf(imagesDir) === 0 }),
    "persistablePopup: a copy lands outside the images dir", copies.length)
  console.assert(copies.every(function (copy) { return copy.from !== copy.to }), "persistablePopup: a file is copied onto itself", copies.length)
  console.assert(PERSISTED_IMAGE_ROLES.every(function (role) { return String(out[role] || "").indexOf("image://") !== 0 }),
    "persistablePopup: a url of a live notification is saved")
  console.assert(imageStem(out) === imageStem(entry), "persistablePopup: the saved entry names another file", imageStem(out))
  return { entry: out, copies: copies }
}

function serializePopup(entry) {
  var line = JSON.stringify(popupEntry(entry))
  console.assert(line.indexOf("\n") < 0, "serializePopup: an entry over two lines reads back as none", line.length)
  console.assert(parsePopupFiles(line).length === 1, "serializePopup: the written entry does not read back", line.length)
  return line
}

function parsePopupFiles(raw) {
  console.assert(raw === undefined || raw === null || typeof raw === "string", "parsePopupFiles: the files are no text", typeof raw)
  var entries = []
  String(raw || "").split("\n").forEach(function(line) {
    if (!line.trim()) return
    try {
      var value = JSON.parse(line)
      if (value && typeof value === "object") entries.push(popupEntry(value))
    } catch (e) {
    }
  })
  return entries.sort(function(a, b) { return b.timestamp - a.timestamp })
}

function popupExpired(entry, duration, now) {
  console.assert(now > 0, "popupExpired: now is no time", now)
  console.assert(duration >= 0, "popupExpired: a negative duration", duration)
  if (entry.deadline) return now >= entry.deadline
  return duration > 0 && now - entry.timestamp >= duration
}

// The bar's history list from the popup and history files' lines: one entry per notification, newest first.
function historyList(raw) {
  console.assert(raw === undefined || raw === null || typeof raw === "string", "historyList: the files are no text", typeof raw)
  var seen = {}
  var rows = []
  String(raw || "").split("\n").forEach(function(line) {
    var entry = null
    try { entry = JSON.parse(line) } catch (e) { return }
    if (!entry || typeof entry !== "object" || Array.isArray(entry)) return
    var key = entry.timestamp + ":" + entry.originalId
    if (seen[key]) return
    seen[key] = true
    rows.push(entry)
  })
  var newestFirst = rows.sort(function(a, b) { return (b.timestamp || 0) - (a.timestamp || 0) })
  console.assert(newestFirst.length === Object.keys(seen).length, "historyList: one notification is listed twice", newestFirst.length)
  return newestFirst
}

// the lab sends an alert to ntfy and to its telegram bot: telegram, also on the phone, is the one kept
var ALERT_TWIN_MS = 120000
// how long an ntfy alert waits for its telegram twin while telegram runs here
var ALERT_HOLD_MS = 15000
var ALERT_PHRASE_MIN = 20

function alertSource(app) {
  var name = String(app || "").toLowerCase()
  if (name === "ntfy" || name === "ntfy-notify") return "ntfy"
  if (name.indexOf("telegram") >= 0) return "telegram"
  return ""
}

function alertPhrases(summary, body) {
  var phrases = (String(summary || "") + "\n" + stripImageTags(String(body || ""))).split("\n").map(function(line) {
    return line.toLowerCase().replace(/^(firing|resolved):\s*/, "").replace(/^[-\u2022*]\s*/, "").replace(/\u2026$/, "").replace(/\s+/g, " ").trim()
  }).filter(function(line) { return line.length >= ALERT_PHRASE_MIN })
  console.assert(phrases.every(function (phrase) { return phrase.indexOf("\n") < 0 }), "alertPhrases: a phrase over two lines", phrases.length)
  console.assert(phrases.every(function (phrase) { return phrase === phrase.trim() }), "alertPhrases: a phrase keeps its margin", phrases.length)
  return phrases
}

function alertTwins(a, b) {
  console.assert(a !== b, "alertTwins: an alert is compared with itself", a.length)
  console.assert(a.every(function (phrase) { return phrase.length >= ALERT_PHRASE_MIN }),
    "alertTwins: a phrase too short to tell an alert by", a.length)
  console.assert(b.every(function (phrase) { return phrase.length >= ALERT_PHRASE_MIN }),
    "alertTwins: a phrase too short to tell an alert by", b.length)
  return a.some(function(x) { return b.some(function(y) { return x.indexOf(y) === 0 || y.indexOf(x) === 0 }) })
}
