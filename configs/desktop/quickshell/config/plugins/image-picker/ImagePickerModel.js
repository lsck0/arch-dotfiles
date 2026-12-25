.pragma library

function nameForPath(path) {
  console.assert(typeof path === "string", "nameForPath: the path is no text", typeof path)
  return String(path || "").split("/").pop().replace(/\.[^/.]+$/, "")
}

function titleCase(name) {
  console.assert(typeof name === "string", "titleCase: the name is no text", typeof name)
  return name.replace(/[-_]+/g, " ").replace(/\b\w/g, function(match) { return match.toUpperCase() })
}

// A theme's name, else the work's title from the credits, else the file name (which leads with the artist)
function labelForImage(image) {
  console.assert(image.filePath !== "", "labelForImage: a row without a file")
  if (image.displayName) return titleCase(image.displayName)
  return image.title || titleCase(nameForPath(image.filePath))
}

function paletteParse(text) {
  console.assert(text === undefined || typeof text === "string", "paletteParse: the palette column is no text", typeof text)
  try {
    return text ? JSON.parse(text) : null
  } catch (e) {
    return null
  }
}

// one image per file name: the first row naming it wins
function loadRows(rows) {
  console.assert(rows === undefined || rows === null || typeof rows === "string", "loadRows: list.nu's rows are no text", typeof rows)
  var seen = {}
  var images = String(rows || "").split("\n").map(function(row) { return row.split("\t") }).filter(function(columns) {
    var fileName = columns[0].split("/").pop()
    if (!columns[0] || seen[fileName]) return false
    seen[fileName] = true
    return true
  }).map(function(columns) {
    return { filePath: columns[0], thumbnailPath: columns[1] || columns[0], displayName: columns[2] || "", artist: columns[3] || "",
      title: columns[4] || "", palette: paletteParse(columns[5]) }
  })
  console.assert(images.length === Object.keys(seen).length, "loadRows: two rows for one file name", images.length)
  console.assert(images.every(function(image) { return image.filePath !== "" }), "loadRows: a row without a file")
  return images
}

// What applying a row hands to dot theme, and what it is recalled by: a theme's name, else the wallpaper's path.
function pickFor(image) {
  var pick = image.displayName || image.filePath
  console.assert(!!pick, "pickFor: a row nothing can apply", image.filePath)
  return pick
}

// "light" or "dark" for a theme, "" for a wallpaper
function modeOf(image) {
  if (!image.palette || !image.palette.special) return ""
  console.assert(/^#[0-9a-fA-F]{6}$/.test(image.palette.special.background),
    "modeOf: the theme's background is no hex color", image.palette.special.background)
  var bg = parseInt(String(image.palette.special.background).slice(1), 16)
  return luma({ r: (bg >> 16) / 255, g: (bg >> 8 & 255) / 255, b: (bg & 255) / 255 }) > 0.5 ? "light" : "dark"
}

// Every word occurs in the file name, the theme name, its mode, the artist or the title, in any order.
function matches(image, words) {
  console.assert(words.every(function(word) { return word === word.toLowerCase() }), "matches: a word in upper case never matches", words.length)
  console.assert(words.every(function(word) { return word !== "" }), "matches: an empty word matches every row", words.length)
  var fields = [nameForPath(image.filePath), image.displayName, modeOf(image), image.artist, image.title || ""]
  var text = fields.join(" ").toLowerCase().replace(/[-_]+/g, " ")
  return words.every(function(word) { return text.indexOf(word) !== -1 })
}

// The row a pick names; the first when none does.
function indexOfPick(images, pick) {
  var index = Math.max(0, images.findIndex(function(image) { return pickFor(image) === pick }))
  console.assert(index === 0 || pickFor(images[index]) === pick, "indexOfPick: the row is another pick's", index)
  console.assert(index < Math.max(1, images.length), "indexOfPick: past the last row", index)
  return index
}

// list.nu recent's rows: "<theme|wallpaper>\t<pick>\t<thumb>\t<the theme's palette as json>"
function loadRecent(rows) {
  var recent = String(rows || "").split("\n").filter(Boolean).map(function(row) {
    var columns = row.split("\t")
    return { kind: columns[0], pick: columns[1], thumbnailPath: columns[2], label: columns[4] || titleCase(nameForPath(columns[1])),
      palette: paletteParse(columns[3]) }
  })
  console.assert(recent.every(function(entry) { return entry.kind === "theme" || entry.kind === "wallpaper" }),
    "loadRecent: a kind list.nu does not print")
  console.assert(recent.every(function(entry) { return !!entry.pick }), "loadRecent: a recent row without its pick")
  return recent
}

// recent tiles with slots: per kind the newest `shown` picks but current's [wallpaper, theme], wallpapers first
function recentTiles(recent, current, shown) {
  console.assert(current.length === 2, "recentTiles: current is [wallpaper, theme]", current.length)
  console.assert(shown > 0, "recentTiles: no room for a tile", shown)
  function last(kind, inEffect) {
    return recent.filter(function(entry) { return entry.kind === kind && entry.pick !== inEffect }).slice(0, shown)
  }
  var tiles = last("wallpaper", current[0]).concat(last("theme", current[1]))
    .map(function(entry, slot) { return Object.assign({}, entry, { slot: slot }) })
  console.assert(tiles.length <= shown * 2, "recentTiles: more tiles than two kinds hold", tiles.length)
  console.assert(tiles.every(function(tile) { return tile.pick !== current[0] || tile.kind !== "wallpaper" }),
    "recentTiles: the wallpaper in effect is offered again", current[0])
  console.assert(tiles.every(function(tile, slot) { return tile.slot === slot }), "recentTiles: a tile off its slot")
  return tiles
}

function hex2(v) {
  console.assert(!isNaN(v), "hex2: a color channel is no number")
  var s = Math.round(Math.max(0, Math.min(1, v)) * 255).toString(16)
  var digits = s.length < 2 ? "0" + s : s
  console.assert(digits.length === 2, "hex2: a channel is not two digits", digits)
  return digits
}

function hexOf(c) {
  var hex = "#" + hex2(c.r) + hex2(c.g) + hex2(c.b)
  console.assert(/^#[0-9a-f]{6}$/.test(hex), "hexOf: no hex color", hex)
  return hex
}

function luma(c) {
  console.assert(isFinite(c.r + c.g + c.b), "luma: a channel is no number")
  var brightness = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
  console.assert(brightness >= 0, "luma: darker than black", brightness)
  console.assert(brightness < 1.001, "luma: brighter than white", brightness)
  return brightness
}

function saturation(c) {
  var max = Math.max(c.r, c.g, c.b), min = Math.min(c.r, c.g, c.b)
  var share = max <= 0 ? 0 : (max - min) / max
  console.assert(share >= 0, "saturation: the darkest channel is above the brightest", share)
  console.assert(share <= 1, "saturation: a channel below zero", share)
  return share
}

function hueOf(c) {
  var max = Math.max(c.r, c.g, c.b), min = Math.min(c.r, c.g, c.b), d = max - min
  if (d <= 0) return 0
  var h = max === c.r ? ((c.g - c.b) / d) % 6 : max === c.g ? (c.b - c.r) / d + 2 : (c.r - c.g) / d + 4
  console.assert(h > -1, "hueOf: the hue is below the red sextant", h)
  var degrees = (h * 60 + 360) % 360
  console.assert(degrees >= 0, "hueOf: a negative hue", degrees)
  console.assert(degrees < 360, "hueOf: the hue is off the circle", degrees)
  return degrees
}

function redDistance(c) {
  var h = hueOf(c)
  var distance = Math.min(h, 360 - h)
  console.assert(distance >= 0, "redDistance: a negative distance", distance)
  console.assert(distance <= 180, "redDistance: further than the opposite hue", distance)
  return distance
}

function rawFromSwatches(swatches) {
  var list = Array.from(swatches || []).filter(function(s) { return s && isFinite(s.r) && isFinite(s.g) && isFinite(s.b) })
    .map(function(s) { return { r: s.r, g: s.g, b: s.b } })
  if (list.length < 3) return {}
  list.sort(function(a, b) { return luma(a) - luma(b) })
  console.assert(luma(list[0]) <= luma(list[list.length - 1]), "rawFromSwatches: the background is lighter than the text")
  var bg = list[0], fg = list[list.length - 1]
  var mids = list.slice(1, list.length - 1)
  console.assert(mids.length >= 1, "rawFromSwatches: no color between background and text", mids.length)
  var bySat = mids.slice().sort(function(a, b) { return saturation(b) - saturation(a) })
  console.assert(saturation(bySat[0]) >= saturation(bySat[bySat.length - 1]), "rawFromSwatches: the accent is duller than the muted color")
  var accent = bySat[0] || fg
  var muted = bySat[bySat.length - 1] || bg
  var urgent = mids.slice().sort(function(a, b) { return redDistance(a) - redDistance(b) })[0] || accent
  var colors = { color1: hexOf(urgent), color4: hexOf(accent), color8: hexOf(muted) }
  var slots = ["color2", "color3", "color5", "color6"]
  for (var k = 0; k < slots.length && k + 1 < bySat.length; k++) colors[slots[k]] = hexOf(bySat[k + 1])
  console.assert(["color1", "color4", "color8"].every(function(slot) { return slots.indexOf(slot) < 0 }),
    "rawFromSwatches: a filler takes a named color's slot")
  console.assert(Object.keys(colors).length === 3 + Math.min(slots.length, bySat.length - 1),
    "rawFromSwatches: a color was written twice", Object.keys(colors).length)
  return { special: { background: hexOf(bg), foreground: hexOf(fg) }, colors: colors }
}
