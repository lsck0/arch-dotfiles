import QtQuick
import qs.Commons

Item {
  id: root

  property Image image: null
  property bool active: false
  property bool animate: true
  // holds the frame timer while nobody can see the field (screens off); the picture stays as it is
  property bool paused: false

  // sparse to dense: on a dark theme the bright cells are the dense ones, on a light theme the dark cells
  readonly property string ramp: Style.translucency.light ? "@%#*+=-:. " : " .:-=+*#%@"
  readonly property int maxCols: 240
  readonly property int maxRows: 70
  readonly property real glyphAspect: 0.6
  readonly property int developMs: 4000
  readonly property int frameMs: 40
  readonly property real paletteNudge: 0.3
  readonly property int rainFallMs: 2600
  readonly property int rainTrail: 10

  readonly property real cellH: Math.max(height / maxRows, Style.font.caption)
  readonly property real cellW: Math.max(width / maxCols, cellH * glyphAspect)
  // capped: while the screen's size arrives, cellW and cellH still belong to the old one
  readonly property int cols: Math.max(1, Math.min(maxCols, Math.floor(width / cellW)))
  readonly property int rows: Math.max(1, Math.min(maxRows, Math.floor(height / cellH)))
  readonly property string fontFamily: Style.font.family

  property var glyphs: null
  property var colors: null
  property var heads: []
  property var rain: []
  property int frames: 0
  // the canvas samples a grab of sampleImage, one pixel a cell: loading the wallpaper itself would decode it whole
  property var grab: null
  property int grabSerial: 0

  function grabRelease() {
    root.grabSerial++
    if (root.grab) canvas.unloadImage(root.grab.url)
    root.grab = null
  }

  function project() {
    timer.stop()
    root.glyphs = null
    root.colors = null
    root.heads = []
    root.rain = []
    root.grabRelease()
    canvas.requestPaint()
    console.assert(root.cols <= root.maxCols, "project: more cells across than the frame budget holds", root.cols)
    console.assert(root.rows <= root.maxRows, "project: more cells down than the frame budget holds", root.rows)
    if (sampleImage.status !== Image.Ready) return
    var serial = root.grabSerial
    sampleImage.grabToImage(function(result) {
      if (serial !== root.grabSerial || !root.active) return
      console.assert(root.glyphs === null, "project: the field is drawn from an older picture", serial)
      console.assert(root.grab === null, "project: an older picture is never unloaded", serial)
      root.grab = result
      canvas.loadImage(result.url)
      canvas.requestPaint()
    })
  }

  onActiveChanged: {
    if (active) project()
    else {
      timer.stop()
      root.glyphs = null
      root.colors = null
      root.rain = []
      root.grabRelease()
    }
  }

  onColsChanged: if (active) project()
  onRowsChanged: if (active) project()
  onFontFamilyChanged: if (active) project()
  onAnimateChanged: if (active) project()

  onPausedChanged: {
    if (paused) timer.stop()
    else if (active && animate && glyphs) timer.start()
  }

  Image {
    id: sampleImage
    visible: false
    source: root.active && root.image ? root.image.source : ""
    sourceSize: Qt.size(root.cols, root.rows)
    asynchronous: true
    cache: false
    onStatusChanged: if (root.active) root.project()
  }

  Canvas {
    id: canvas
    anchors.fill: parent

    onImageLoaded: requestPaint()

    function sample(ctx) {
      ctx.clearRect(0, 0, width, height)
      ctx.drawImage(root.grab.url, 0, 0, root.cols, root.rows)
      var data = ctx.getImageData(0, 0, root.cols, root.rows).data
      console.assert(data.length === root.cols * root.rows * 4, "sample: the picture is not one pixel a cell", data.length)
      ctx.clearRect(0, 0, root.cols, root.rows)
      var acc = Colors.accent
      var k = root.paletteNudge
      var last = root.ramp.length - 1
      console.assert(last > 0, "sample: the ramp has no two shades", last)
      console.assert(k >= 0, "sample: the palette pushes the colors away", k)
      var g = [], col = []

      for (let i = 0; i < root.cols * root.rows; i++) {
        const r = data[i * 4] / 255, gr = data[i * 4 + 1] / 255, b = data[i * 4 + 2] / 255
        const lum = 0.2126 * r + 0.7152 * gr + 0.0722 * b
        g.push(root.ramp.charAt(Math.round(lum * last)))
        col.push(Qt.rgba(r + (acc.r - r) * k, gr + (acc.g - gr) * k, b + (acc.b - b) * k, 1))
      }

      console.assert(g.length === root.cols * root.rows, "sample: a cell without its glyph", g.length)
      console.assert(col.length === g.length, "sample: a glyph without its color", col.length)
      console.assert(g.every(glyph => glyph !== ""), "sample: a shade past the ramp's end", last)
      root.glyphs = g
      root.colors = col
      var heads = []
      var developFrames = root.developMs / root.frameMs

      for (let c = 0; c < root.cols; c++) {
        const start = Math.random() * root.rows * 0.5
        heads.push({ y: -start, speed: (root.rows + start) / developFrames * (1 + Math.random() * 0.5), drawn: 0 })
      }

      console.assert(heads.length === root.cols, "sample: a column nothing draws", heads.length)
      console.assert(heads.every(head => head.speed > 0), "sample: a head that never falls", developFrames)
      root.heads = heads
    }

    function cell(ctx, c, r, lead) {
      var x = c * root.cellW, y = r * root.cellH
      ctx.clearRect(x, y, root.cellW, root.cellH)
      var glyph = root.glyphs[r * root.cols + c]

      if (lead) {
        ctx.fillStyle = Colors.accent
        glyph = glyph === " " ? "." : glyph
      } else {
        if (glyph === " ") return
        ctx.fillStyle = root.colors[r * root.cols + c]
      }

      ctx.fillText(glyph, x, y)
    }

    function raincell(ctx, c, r, style, forceDot) {
      var x = c * root.cellW, y = r * root.cellH
      ctx.clearRect(x, y, root.cellW, root.cellH)
      var glyph = root.glyphs[r * root.cols + c]
      if (glyph === " ") { if (!forceDot) return; glyph = "." }
      ctx.fillStyle = style
      ctx.fillText(glyph, x, y)
    }

    function rainPaint(ctx) {
      console.assert(root.rain.length === 0 || root.colors.length === root.glyphs.length, "rainPaint: rain over another field", root.rain.length)
      var acc = Colors.accent

      for (let i = 0; i < root.rain.length; i++) {
        const d = root.rain[i]
        const hr = Math.floor(d.y)
        for (let r = hr - d.len - 2; r <= hr; r++) {
          if (r < 0 || r >= root.rows) continue
          const dist = hr - r
          if (dist <= 0) { raincell(ctx, d.c, r, acc, true); continue }
          if (dist <= d.len) {
            const t = dist / d.len
            const bc = root.colors[r * root.cols + d.c]
            raincell(ctx, d.c, r, Qt.rgba(acc.r + (bc.r - acc.r) * t, acc.g + (bc.g - acc.g) * t, acc.b + (bc.b - acc.b) * t, 1), false)
          } else {
            cell(ctx, d.c, r, false)
          }
        }
      }
    }

    onPaint: {
      var ctx = getContext("2d")

      if (!root.glyphs) {
        if (!root.active || !root.grab) {
          ctx.clearRect(0, 0, width, height)
          return
        }
        if (!isImageLoaded(root.grab.url)) { loadImage(root.grab.url); return }
        sample(ctx)
        root.frames = 0
        if (root.animate && !root.paused) timer.start()
        else for (let h = 0; h < root.heads.length; h++) root.heads[h].y = root.rows
      }

      ctx.font = Math.floor(root.cellH) + "px '" + root.fontFamily + "'"
      ctx.textBaseline = "top"

      for (let c = 0; c < root.heads.length; c++) {
        const head = root.heads[c]
        if (!head) continue
        const to = Math.min(Math.floor(head.y), root.rows)
        for (let r = Math.max(0, head.drawn); r < to; r++) cell(ctx, c, r, false)
        if (to >= 0 && to < root.rows) cell(ctx, c, to, true)
        head.drawn = Math.max(head.drawn, to)
        if (to >= root.rows) root.heads[c] = null
      }

      rainPaint(ctx)
    }
  }

  Timer {
    id: timer
    interval: root.frameMs
    repeat: true

    onTriggered: {
      root.frames++
      var moving = false
      var overdue = root.frames * root.frameMs > root.developMs

      for (let c = 0; c < root.heads.length; c++) {
        const head = root.heads[c]
        if (!head) continue
        head.y = overdue ? root.rows : head.y + head.speed
        moving = true
      }

      if (root.animate && overdue) {
        const intensity = Style.fx.matrixRain
        const maxDrops = Math.max(1, Math.round(intensity * 24))
        const fall = root.rows * root.frameMs / root.rainFallMs
        const next = []
        for (let d = 0; d < root.rain.length; d++) {
          const drop = root.rain[d]
          drop.y += drop.speed
          if (drop.y - drop.len <= root.rows) next.push(drop)
        }
        if (next.length < maxDrops && Math.random() < intensity * 0.3)
          next.push({ c: Math.floor(Math.random() * root.cols), y: 0,
                      speed: fall * (0.7 + Math.random() * 0.6),
                      len: 6 + Math.floor(Math.random() * (root.rainTrail - 6)) })
        root.rain = next
        moving = true
      }

      if (!moving) stop()
      canvas.requestPaint()
    }
  }
}
