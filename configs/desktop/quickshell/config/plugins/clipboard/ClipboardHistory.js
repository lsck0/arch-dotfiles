.pragma library

// addedMs is the wall-clock time an entry entered the history; expireEntries drops by it
function stamped(entry, value) {
  console.assert(entry !== value, "stamped: the entry is the raw value, unnormalized", entry.type)
  console.assert(entry.addedMs === undefined, "stamped: the entry already has a stamp", entry.addedMs)
  var addedMs = Number(value.addedMs)
  if (addedMs > 0) entry.addedMs = addedMs
  return entry
}

function normalizeEntry(value) {
  if (typeof value === "string")
    return value.trim().length > 0 ? { type: "text", text: value } : null

  if (!value || typeof value !== "object") return null

  var type = String(value.type || value.kind || "")
  if (type === "text") {
    var text = String(value.text || "")
    return text.trim().length > 0 ? stamped({ type: "text", text: text }, value) : null
  }

  if (type === "image") {
    var path = String(value.path || "")
    if (!path) return null
    var entry = { type: "image", path: path, mime: String(value.mime || "image/png") }
    if (value.capturedAt !== undefined && value.capturedAt !== null)
      entry.capturedAt = String(value.capturedAt)
    return stamped(entry, value)
  }

  return null
}

function entryKey(entry) {
  console.assert(!entry || entry.type === "image" || entry.type === "text", "entryKey: an entry of no known type", entry && entry.type)
  console.assert(!entry || entry.type !== "image" || entry.path !== "", "entryKey: an image entry without its file")
  if (!entry) return ""
  if (entry.type === "image") return "image:" + String(entry.path || "")
  return "text:" + String(entry.text || "")
}

function parseHistory(raw) {
  console.assert(raw === undefined || raw === null || typeof raw === "string", "parseHistory: the saved history is no text", typeof raw)
  try {
    var parsed = JSON.parse(String(raw || "[]"))
    return Array.isArray(parsed) ? parsed.map(function (value) { return normalizeEntry(value) }).filter(Boolean) : []
  } catch (e) {
    return []
  }
}

// An entry saved without a stamp counts from nowMs, so it expires too; true when one was stamped.
function stampUnstamped(history, nowMs) {
  console.assert(nowMs > 0, "stampUnstamped: now is no time", nowMs)
  var unstamped = history.filter(function (entry) { return entry.addedMs === undefined })
  unstamped.forEach(function (entry) { entry.addedMs = nowMs })
  console.assert(history.every(function (entry) { return entry.addedMs > 0 }), "stampUnstamped: an entry is left without a stamp", history.length)
  return unstamped.length > 0
}

function expireEntries(history, nowMs, maxAgeMs) {
  console.assert(nowMs > 0, "expireEntries: now is no time", nowMs)
  console.assert(maxAgeMs > 0, "expireEntries: every entry expires at once", maxAgeMs)
  console.assert(history.every(function (entry) { return entry.addedMs > 0 }),
    "expireEntries: an unstamped entry never compares as old", history.length)
  var kept = history.filter(function (entry) { return nowMs - entry.addedMs < maxAgeMs })
  console.assert(kept.length <= history.length, "expireEntries: expiry added an entry", kept.length)
  return kept
}

// Milliseconds until the oldest entry expires, -1 for an empty history.
function expiryDueMs(history, nowMs, maxAgeMs) {
  console.assert(maxAgeMs > 0, "expiryDueMs: every entry expires at once", maxAgeMs)
  if (history.length === 0) return -1
  var oldestMs = history.reduce(function (min, entry) { return Math.min(min, entry.addedMs) }, Infinity)
  console.assert(isFinite(oldestMs), "expiryDueMs: no entry has a stamp", oldestMs)
  var dueMs = Math.max(0, oldestMs + maxAgeMs - nowMs)
  console.assert(dueMs >= 0, "expiryDueMs: an expiry before now", dueMs)
  console.assert(oldestMs > nowMs || dueMs <= maxAgeMs, "expiryDueMs: due later than a full age", dueMs)
  return dueMs
}

function addEntry(history, entry, limit, nowMs) {
  console.assert(history.length <= limit, "addEntry: the history came in over its cap", history.length)
  console.assert(limit > 0, "addEntry: the cap holds no entry", limit)
  console.assert(nowMs > 0, "addEntry: now is no time", nowMs)
  var normalized = normalizeEntry(entry)
  if (!normalized) return history.slice(0, limit)
  normalized.addedMs = nowMs

  var key = entryKey(normalized)
  var next = [normalized]

  // the history holds normalized entries only: kept as they are, their search index stays with them
  for (var i = 0; i < history.length && next.length < limit; i++) {
    if (entryKey(history[i]) !== key) next.push(history[i])
  }

  console.assert(next.length <= limit, "addEntry: the history is over its cap", next.length)
  console.assert(next.length <= history.length + 1, "addEntry: one copy added more than one entry", next.length)
  console.assert(next.length >= Math.min(history.length, limit), "addEntry: one copy dropped more than its double", next.length)
  console.assert(next[0] === normalized, "addEntry: the new entry is not the first")
  console.assert(next.slice(1).every(function (kept) { return entryKey(kept) !== key }), "addEntry: the new entry is still in the list below")
  return next
}

function removeEntryAt(history, index) {
  console.assert(Number.isInteger(index), "removeEntryAt: the index is no integer", index)
  var next = history.slice()
  if (index >= 0 && index < next.length) next.splice(index, 1)
  console.assert(next.length === history.length - (index >= 0 && index < history.length ? 1 : 0),
    "removeEntryAt: not exactly the one entry gone", next.length)
  console.assert(next.indexOf(history[index]) < 0, "removeEntryAt: the entry is still there", index)
  return next
}

function parseEntryJson(line) {
  var raw = String(line || "").trim()
  if (!raw) return null
  console.assert(raw.indexOf("\n") < 0, "parseEntryJson: more than capture.nu's one line", raw.length)
  try { return normalizeEntry(JSON.parse(raw)) } catch (e) { return null }
}

function searchableText(entry, paths) {
  console.assert(entry.type === "image" || Array.isArray(paths), "searchableText: the file paths are no list", typeof paths)
  if (entry.type === "image") return "image " + String(entry.mime || "") + " " + String(entry.capturedAt || "")
  return String(entry.text || "") + " " + pathsText(paths)
}

// the lowercased search text and file paths, built once per entry; not enumerable, so the saved json leaves it out
function searchIndex(entry) {
  if (entry.searchIndex === undefined) {
    var paths = filePaths(entry)
    Object.defineProperty(entry, "searchIndex", { value: { paths: paths, text: searchableText(entry, paths).toLowerCase() } })
  }
  console.assert(entry.type === "text" || entry.searchIndex.paths.length === 0, "searchIndex: an image with file paths", entry.type)
  console.assert(Object.keys(entry).indexOf("searchIndex") < 0, "searchIndex: the index would be saved with the entry")
  return entry.searchIndex
}

function decodeFileUri(uri) {
  var value = String(uri || "").trim()
  if (value.indexOf("file://") !== 0) return ""

  var path = value.substring(7)
  if (path.indexOf("localhost/") === 0) path = path.substring(9)
  if (path.charAt(0) !== "/") return ""

  try { return decodeURIComponent(path) } catch (e) { return path }
}

function filePaths(entry) {
  if (!entry || entry.type !== "text") return []

  // a uri-list: every line a file URI, blank and # lines aside; a URI inside other text keeps the entry text
  var lines = String(entry.text || "").split(/\r?\n/)
  var paths = []
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    if (line === "" || line.charAt(0) === "#") continue
    var path = decodeFileUri(line)
    if (!path) return []
    paths.push(path)
  }
  console.assert(paths.length <= lines.length, "filePaths: more paths than lines", paths.length)
  console.assert(paths.every(function (path) { return path.charAt(0) === "/" }), "filePaths: a path that is not absolute", paths.length)
  return paths
}

function fileName(path) {
  return String(path || "").split("/").pop()
}

function isImagePath(path) {
  console.assert(String(path || "").charAt(0) === "/", "isImagePath: the path is not absolute")
  return /\.(png|jpe?g|webp|gif|bmp|tiff?)$/i.test(String(path || ""))
}

function pathsText(paths) {
  console.assert(Array.isArray(paths), "pathsText: the file paths are no list", typeof paths)
  if (paths.length === 0) return ""
  if (paths.length === 1) return fileName(paths[0])
  return paths.length + " files"
}

function previewText(entry, paths, text) {
  console.assert(entry.type === "image" || typeof text === "string", "previewText: a text row without its text", typeof text)
  if (entry.type === "image") return entry.capturedAt ? "Image from " + entry.capturedAt : "Image"
  return paths.length > 0 ? pathsText(paths) : text.replace(/\s+/g, " ")
}

// a file entry goes back on the clipboard as the uri-list it came as, one CRLF-terminated URI per line
function uriListText(entry) {
  console.assert(entry.type === "text", "uriListText: only a text entry holds a uri-list", entry.type)
  var uris = String(entry && entry.text || "").split(/\r?\n/)
    console.assert(uris.length === searchIndex(entry).paths.length, "uriListText: a file of the entry is lost", uris.length)
    .filter(function (line) { return decodeFileUri(line) }).map(function (line) { return line.trim() })
  return uris.length > 0 ? uris.join("\r\n") + "\r\n" : ""
}

function fullText(entry) {
  if (!entry) return ""
  var paths = searchIndex(entry).paths
  console.assert(entry.type === "text" || paths.length === 0, "fullText: an image with file paths", paths.length)
  if (paths.length > 0) return paths.join("\n")
  return String(entry.text || "")
}

// what ALT+ENTER may hand xdg-open: a web link or an absolute path, never other text a handler could read as a scheme
// or command; "" for anything else
function openTarget(text) {
  var trimmed = String(text || "").trim()
  var target = /^https?:\/\/\S+$/.test(trimmed) || /^\/[^\n]*$/.test(trimmed) ? trimmed : ""
  console.assert(target.indexOf("\n") < 0, "openTarget: the target is more than one line", target.length)
  return target
}

function copyText(entry) {
  if (!entry || entry.type === "image") return ""
  console.assert(entry.type === "text", "copyText: only text is copied as text", entry.type)
  return searchIndex(entry).paths.length > 0 ? uriListText(entry) : String(entry.text || "")
}

var displayTextLimit = 8192

function cappedText(text) {
  if (text.length <= displayTextLimit) return text
  var cut = text.lastIndexOf("\n", displayTextLimit)
  var capped = text.slice(0, cut > 0 ? cut : displayTextLimit)
  console.assert(capped.length <= displayTextLimit, "cappedText: a row over its display cap", capped.length)
  console.assert(capped.length > 0, "cappedText: the cap left nothing of a long text", text.length)
  return capped
}

// rows carry only capped text: the whole entry is history[historyIndex], read by fullText and copyText on use
function displayRows(history, query, limit) {
  console.assert(limit > 0, "displayRows: no room for a row", limit)
  var needle = String(query || "").trim().toLowerCase()
  var rows = []

  for (var i = 0; i < history.length; i++) {
    var entry = history[i]
    var index = searchIndex(entry)
    if (needle && index.text.indexOf(needle) < 0) continue

    var paths = index.paths
    var isFile = paths.length > 0
    var isImage = entry.type === "image"
    var text = isImage ? "" : cappedText(isFile ? paths.join("\n") : String(entry.text || ""))
    var previewPath = isImage ? String(entry.path || "") : (isFile && paths.length === 1 && isImagePath(paths[0]) ? paths[0] : "")
    rows.push({
      entryType: isFile ? "file" : entry.type,
      paneText: text,
      previewText: previewText(entry, paths, text),
      previewImage: previewPath,
      path: isImage ? String(entry.path || "") : (isFile && paths.length === 1 ? paths[0] : ""),
      mime: isImage ? String(entry.mime || "image/png") : (isFile ? "text/uri-list" : "text/plain"),
      historyIndex: i
    })
    if (rows.length >= limit) break
  }

  console.assert(rows.length <= limit, "displayRows: more rows than the list shows", rows.length)
  console.assert(rows.length <= history.length, "displayRows: more rows than entries", rows.length)
  console.assert(needle !== "" || rows.length === Math.min(limit, history.length), "displayRows: an unfiltered list hides entries", rows.length)
  console.assert(rows.every(function (row) { return history[row.historyIndex] !== undefined }),
    "displayRows: a row points outside the history", history.length)
  console.assert(rows.every(function (row, i) { return i === 0 || row.historyIndex > rows[i - 1].historyIndex }),
    "displayRows: the rows are not newest first", rows.length)
  console.assert(rows.every(function (row) { return row.paneText.length <= displayTextLimit }),
    "displayRows: a row over its display cap", rows.length)
  return rows
}
