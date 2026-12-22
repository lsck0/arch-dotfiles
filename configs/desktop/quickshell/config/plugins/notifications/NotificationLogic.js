.pragma library

var URGENCY_NORMAL = 1
var URGENCY_CRITICAL = 2

function isChromiumDerived(app, appIcon) {
  return /chrom|brave|vivaldi|microsoft-edge|opera/.test((String(app || "") + "\n" + String(appIcon || "")).toLowerCase())
}

// until stable: one pass would let a nested tag rebuild an <img> that StyledText then fetches
function stripImageTags(text) {
  var prev
  do {
    prev = text
    text = text.replace(/<[^A-Za-z0-9>]*img(?![A-Za-z0-9])[^>]*(?:>|$)/gi, "")
  } while (text !== prev)
  return text
}

// sanitizeBody's text as StyledText
// one line break per paragraph: a blank line wastes one of the card's few body lines and ends the elided preview
function styledBody(sanitized) {
  return joinHyphens(String(sanitized || "").trim().replace(/[ \t]*(?:\r\n|\r|\n)\s*/g, "<br/>"))
}

// a word joiner after each hyphen outside a tag: the line breaker would split a unit name or a command flag there
function joinHyphens(text) {
  return String(text || "").replace(/(<[^>]*>)|-/g, function (match, tag) { return tag ? tag : "-\u2060" })
}

function sanitizeBody(body, app, appIcon) {
  var text = stripImageTags(String(body || ""))
  if (!isChromiumDerived(app, appIcon)) return text

  return text
    .replace(/^\s*<a\b[^>]*>\s*(?:https?:\/\/|www\.)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?::\d+)?(?:\/[^<\s]*)?\s*<\/a>\s*/i, "")
    .replace(/^\s*(?:https?:\/\/|www\.)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?::\d+)?(?:\/\S*)?\s+/i, "")
}

function summaryStartsWithGlyph(summary) {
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

function shouldBypassDnd(notification) {
  var appName = String((notification && notification.appName) || "")
  return appName === ACTION_APP
    || (DND_CRITICAL_APPS.indexOf(appName) >= 0 && notification.urgency === URGENCY_CRITICAL)
}

function isEphemeralApp(appName) {
  return appName === "notify-send" || appName === ACTION_APP || appName === TOGGLES_APP
}

// whether a shown toast's file moves to history when it closes, rather than being deleted
function archivesOnClose(row) {
  if (row && row.transient) return false
  return !(row && row.app === TOGGLES_APP && row.urgency !== URGENCY_CRITICAL)
}

function stringHint(hints, name) {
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
  return parsed
}

function nonNegative(value) {
  var n = Number(value || 0)
  return isFinite(n) && n > 0 ? n : 0
}

var DEFAULT_APP_NAMES = ["notify-send"]

function legacyIcon(icon) {
  return String(icon || "").replace(/^gtk-dialog-(info|warning|error|question)$/, "dialog-$1")
}

function snapshotOf(notification, timestamp, entryName, entryIcon) {
  var n = notification || {}
  var id = n.id || 0
  var named = n.appName && DEFAULT_APP_NAMES.indexOf(n.appName) < 0 ? n.appName : ""
  return {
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
}

// mark-read is noise; reply needs the app anyway, and clicking the toast opens the app there
var HIDDEN_ACTION_IDS = ["mail-mark-read", "mark", "mark-read", "mark_read", "inline-reply", "reply"]

function isHiddenAction(identifier, text) {
  var id = String(identifier || "").toLowerCase()
  return HIDDEN_ACTION_IDS.indexOf(id) >= 0 || /^\s*(?:mark (?:as )?read|reply)\s*$/i.test(String(text || ""))
}

var POPUP_ROLES = ["app", "appIcon", "summary", "body", "image", "glyph", "execArgv", "urgency", "expireTimeout"]

function popupRowChanged(row, updated) {
  return POPUP_ROLES.some(function(role) { return row[role] !== updated[role] })
}

// toasts at once: the older groups fold into the column's "+N" row, which opens the history panel
var TOAST_COUNT_MAX = 5

// Per popup row, newest first, the size of the toast it draws: its group's count on the group's first row, 0 on a row
// folded under it or past the cap. A row folds under the shown one above of its app; a critical one is a toast of its
// own and stays past the cap. hidden counts the rows past the cap.
function toastLayout(rows, countMax) {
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
  return { sizes: sizes, hidden: hidden }
}

// image-path reaches Notification.image through the icon provider, which draws a missing file or icon as a
// checkerboard: the path or icon name behind such a url, else ""
var ICON_PROVIDER_URL = "image://icon/"

function iconProviderTarget(image) {
  var s = String(image || "")
  return s.indexOf(ICON_PROVIDER_URL) === 0 ? s.slice(ICON_PROVIDER_URL.length) : ""
}

function replacementSnapshot(notification, originalId, timestamp, entryName, entryIcon) {
  var updated = snapshotOf(notification, timestamp, entryName, entryIcon)
  updated.id = originalId
  updated.originalId = originalId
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
  return entry
}

function popupEntry(value) {
  var entry = historyEntry(value)
  entry.expireTimeout = nonNegative((value || {}).expireTimeout)
  var deadline = nonNegative((value || {}).deadline)
  if (deadline > 0) entry.deadline = deadline
  return entry
}

function imageStem(entry) {
  var e = entry || {}
  return String(e.timestamp || 0) + "-" + String(e.originalId || 0)
}

function popupFileName(entry) {
  return imageStem(entry) + ".json"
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
  return ["/tmp/", "/var/tmp/", "/dev/shm/", "/usr/share/", "/opt/", "/var/lib/flatpak/exports/share/", runtimeDir + "/",
    home + "/.cache/", home + "/.local/share/", home + "/pictures/"]
}

function imageSourceAllowed(path, sourceDirs) {
  if (path.split("/").indexOf("..") >= 0) return false
  return (sourceDirs || []).some(function(dir) { return path.indexOf(dir) === 0 })
}

function persistablePopup(entry, imagesDir, sourceDirs) {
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
  return { entry: out, copies: copies }
}

function serializePopup(entry) {
  return JSON.stringify(popupEntry(entry))
}

function parsePopupFiles(raw) {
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
  if (entry.deadline) return now >= entry.deadline
  return duration > 0 && now - entry.timestamp >= duration
}

// The bar's history list from the popup and history files' lines: one entry per notification, newest first.
function historyList(raw) {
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
  return rows.sort(function(a, b) { return (b.timestamp || 0) - (a.timestamp || 0) })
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
  return (String(summary || "") + "\n" + stripImageTags(String(body || ""))).split("\n").map(function(line) {
    return line.toLowerCase().replace(/^(firing|resolved):\s*/, "").replace(/^[-\u2022*]\s*/, "").replace(/\u2026$/, "").replace(/\s+/g, " ").trim()
  }).filter(function(line) { return line.length >= ALERT_PHRASE_MIN })
}

function alertTwins(a, b) {
  return a.some(function(x) { return b.some(function(y) { return x.indexOf(y) === 0 || y.indexOf(x) === 0 }) })
}
