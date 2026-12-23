.pragma library

function nameForPath(path) {
  return String(path || "").split("/").pop().replace(/\.[^/.]+$/, "")
}

function titleCase(name) {
  return name.replace(/[-_]+/g, " ").replace(/\b\w/g, function(match) { return match.toUpperCase() })
}

// A theme's name, else the work's title from the credits, else the file name (which leads with the artist)
function labelForImage(image) {
  if (image.displayName) return titleCase(image.displayName)
  return image.title || titleCase(nameForPath(image.filePath))
}

function paletteParse(text) {
  try {
    return text ? JSON.parse(text) : null
  } catch (e) {
    return null
  }
}

// one image per file name: the first row naming it wins
function loadRows(rows) {
  var seen = {}
  return String(rows || "").split("\n").map(function(row) { return row.split("\t") }).filter(function(columns) {
    var fileName = columns[0].split("/").pop()
    if (!columns[0] || seen[fileName]) return false
    seen[fileName] = true
    return true
  }).map(function(columns) {
    return { filePath: columns[0], thumbnailPath: columns[1] || columns[0], displayName: columns[2] || "", artist: columns[3] || "",
      title: columns[4] || "", palette: paletteParse(columns[5]) }
  })
}

// What applying a row hands to dot theme, and what it is recalled by: a theme's name, else the wallpaper's path.
function pickFor(image) {
  return image.displayName || image.filePath
}

// "light" or "dark" for a theme, "" for a wallpaper
function modeOf(image) {
  if (!image.palette || !image.palette.special) return ""
  var bg = parseInt(String(image.palette.special.background).slice(1), 16)
  return luma({ r: (bg >> 16) / 255, g: (bg >> 8 & 255) / 255, b: (bg & 255) / 255 }) > 0.5 ? "light" : "dark"
}

// Every word occurs in the file name, the theme name, its mode, the artist or the title, in any order.
function matches(image, words) {
  var text = (nameForPath(image.filePath) + " " + image.displayName + " " + modeOf(image) + " " + image.artist + " " + (image.title || "")).toLowerCase().replace(/[-_]+/g, " ")
  return words.every(function(word) { return text.indexOf(word) !== -1 })
}

// The row a pick names; the first when none does.
function indexOfPick(images, pick) {
  return Math.max(0, images.findIndex(function(image) { return pickFor(image) === pick }))
}

// list.nu recent's rows: "<theme|wallpaper>\t<pick>\t<thumb>\t<the theme's palette as json>"
function loadRecent(rows) {
  return String(rows || "").split("\n").filter(Boolean).map(function(row) {
    var columns = row.split("\t")
    return { kind: columns[0], pick: columns[1], thumbnailPath: columns[2], label: columns[4] || titleCase(nameForPath(columns[1])),
      palette: paletteParse(columns[3]) }
  })
}

// recent tiles with slots: per kind the newest `shown` picks but current's [wallpaper, theme], wallpapers first
function recentTiles(recent, current, shown) {
  function last(kind, inEffect) {
    return recent.filter(function(entry) { return entry.kind === kind && entry.pick !== inEffect }).slice(0, shown)
  }
  return last("wallpaper", current[0]).concat(last("theme", current[1]))
    .map(function(entry, slot) { return Object.assign({}, entry, { slot: slot }) })
}

function hex2(v) {
  var s = Math.round(Math.max(0, Math.min(1, v)) * 255).toString(16)
  return s.length < 2 ? "0" + s : s
}

function hexOf(c) {
  return "#" + hex2(c.r) + hex2(c.g) + hex2(c.b)
}

function luma(c) {
  return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
}

function saturation(c) {
  var max = Math.max(c.r, c.g, c.b), min = Math.min(c.r, c.g, c.b)
  return max <= 0 ? 0 : (max - min) / max
}

function hueOf(c) {
  var max = Math.max(c.r, c.g, c.b), min = Math.min(c.r, c.g, c.b), d = max - min
  if (d <= 0) return 0
  var h = max === c.r ? ((c.g - c.b) / d) % 6 : max === c.g ? (c.b - c.r) / d + 2 : (c.r - c.g) / d + 4
  return (h * 60 + 360) % 360
}

function redDistance(c) {
  var h = hueOf(c)
  return Math.min(h, 360 - h)
}

function rawFromSwatches(swatches) {
  var list = Array.from(swatches || []).filter(function(s) { return s && isFinite(s.r) && isFinite(s.g) && isFinite(s.b) })
    .map(function(s) { return { r: s.r, g: s.g, b: s.b } })
  if (list.length < 3) return {}
  list.sort(function(a, b) { return luma(a) - luma(b) })
  var bg = list[0], fg = list[list.length - 1]
  var mids = list.slice(1, list.length - 1)
  var bySat = mids.slice().sort(function(a, b) { return saturation(b) - saturation(a) })
  var accent = bySat[0] || fg
  var muted = bySat[bySat.length - 1] || bg
  var urgent = mids.slice().sort(function(a, b) { return redDistance(a) - redDistance(b) })[0] || accent
  var colors = { color1: hexOf(urgent), color4: hexOf(accent), color8: hexOf(muted) }
  var slots = ["color2", "color3", "color5", "color6"]
  for (var k = 0; k < slots.length && k + 1 < bySat.length; k++) colors[slots[k]] = hexOf(bySat[k + 1])
  return { special: { background: hexOf(bg), foreground: hexOf(fg) }, colors: colors }
}
