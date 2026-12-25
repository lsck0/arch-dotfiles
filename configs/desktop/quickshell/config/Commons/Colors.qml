pragma Singleton
pragma ComponentBehavior: Bound
import QtQuick
import "Palette.js" as Palette

QtObject {
  id: root
  readonly property string colorsPath: Paths.wal + "/colors.json"
  property color foreground: "#bfbdb6"
  property color background: "#0b0e14"
  // text on the wallpaper itself (the desktop quote): light with a dark halo whatever the theme
  readonly property color wallpaperText: "#f2efe8"
  readonly property color wallpaperShadow: "#000000"
  property color accent: "#39bae6"
  // accent and foreground conditioned for text: readable at Theme.values.textContrast on background and surface
  property color accentText: "#39bae6"
  property color textDim: "#858582"
  property color accent2: "#ffb454"
  property color urgent: "#f07178"
  property color muted: "#565b66"
  readonly property color surface: surfaceOf(background, surfaceLift)
  readonly property real surfaceLift: 0.04
  // the one semantic scale, palette.nu's SEMANTIC_HUES through Palette.js: ok, warn, severe, urgent, plus live (on
  // air) and capturing (a recording or capture running); strokes, dots and tints at Theme.values.semanticContrast
  property color ok: "#3fb950"
  property color warn: "#e6a23c"
  property color severe: "#e8703a"
  property color live: "#e5534b"
  readonly property color capturing: severe
  // the text forms at Theme.values.textContrast; warn and ok stay apart from urgent in lightness, not by hue alone
  property color urgentText: "#f07178"
  property color warnText: "#e6a23c"
  property color okText: "#3fb950"
  readonly property color capturingText: textFor(capturing)
  // accent2 is held at accent2Contrast for strokes and glows; this is its text form
  readonly property color accent2Text: textFor(accent2)
  readonly property color liveBase: "#c0392b"
  readonly property real urgentMinApart: Palette.URGENT_APART_MIN_DEG
  readonly property real urgentMaxTurn: 20
  readonly property real accent2Contrast: Palette.ACCENT2_RATIO
  property bool animatePalette: false
  // the roles colors.json sets, each fading on a change
  readonly property var paletteRoles: ["background", "foreground", "accent", "accentText", "textDim", "accent2", "urgent",
    "muted", "ok", "warn", "severe", "live", "urgentText", "warnText", "okText"]
  readonly property var textRoles: [[foreground, foreground], [textDim, textDim], [accent, accentText], [ok, okText],
    [warn, warnText], [urgent, urgentText]]
  readonly property var alertColors: [warn, warnText, severe, urgent, urgentText]

  readonly property color scrim: Util.alpha(root.background, Style.translucency.scrim)
  readonly property color edge: Util.alpha(root.foreground, Style.surface.edgeAlpha)
  readonly property color panelFill: Util.alpha(root.background, Style.translucency.shell)
  component BarTokens: QtObject {
    property color background: root.panelFill
    property color text: root.foreground
    // on the selected fill of the bar's on mark (Ui/BarPill)
    property color active: root.textOnFill(root.accent, Style.selectedFill)
  }
  readonly property BarTokens bar: BarTokens {}

  component PopupTokens: QtObject {
    property color text: root.foreground
    property color border: Util.alpha(root.accent, 1)
  }
  readonly property PopupTokens popups: PopupTokens {}

  component TooltipTokens: QtObject {
    property color background: root.panelFill
    property color text: root.foreground
    property color border: root.edge
  }
  readonly property TooltipTokens tooltip: TooltipTokens {}

  component NotificationTokens: QtObject {
    property color text: root.foreground
  }
  readonly property NotificationTokens notifications: NotificationTokens {}

  component MenuTokens: QtObject {
    property color text: root.foreground
    property color selectedBackground: Util.alpha(root.accent, Style.selectedFillAlpha)
    property color selectedText: root.foreground
  }
  readonly property MenuTokens menu: MenuTokens {}

  property string rawColors: ""
  property bool syncHold: false
  property var pendingPalette: null
  readonly property int syncHoldMaxMs: 3000
  property Timer holdTimer: Timer {
    interval: root.syncHoldMaxMs
    onTriggered: root.syncHold = false
  }

  property Connections themeWatch: Connections {
    function onRevisionChanged() {
      console.assert(Theme.revision > 0, "onRevisionChanged: told of a theme that was never read")
      if (root.rawColors) root.applyColors(undefined)
    }

    target: Theme
  }

  property WatchedFile colorsFile: WatchedFile {
    path: root.colorsPath
    onLoaded: root.applyColors(text())
  }

  signal paletteSynced(var p)

  // " !" after a value tinted warn, severe or urgent: the scale read without colour
  function alertMark(c) {
    console.assert(c !== undefined, "alertMark: no colour")
    return alertColors.some(a => Qt.colorEqual(a, c)) ? " !" : ""
  }

  // c conditioned for text like accentText: readable at Theme.values.textContrast on background and surface
  function textFor(c) {
    console.assert(c !== undefined, "textFor: no colour")
    // a role's own text form fades with the palette; the walk below would flip from light to dark mid-fade
    for (const [stroke, text] of textRoles) if (Qt.colorEqual(c, stroke) || Qt.colorEqual(c, text)) return text
    return textOnFills(c, [])
  }

  // c conditioned for text on a translucent fill laid over background or surface, and on those two bare
  function textOnFill(c, fill) {
    console.assert(c !== undefined, "textOnFill: no colour")
    console.assert(!!fill && fill.a !== undefined, "textOnFill: no fill to read on", fill)
    return textOnFills(c, [fill])
  }

  // a text form on a list row: stronger while the cursor or the pointer lights the row
  function textOnRow(c, lit) {
    console.assert(typeof lit === "boolean", "textOnRow: lit is no boolean but", lit)
    return lit ? textOnFills(c, [Style.selectedFill, Style.hoverFill]) : c
  }

  function textOnFills(c, fills) {
    var bgs = []

    for (const b of [background, surface]) {
      const under = [b.r, b.g, b.b]
      bgs.push(under)
      for (const fill of fills) bgs.push(Palette.mix(under, [fill.r, fill.g, fill.b], fill.a))
    }

    console.assert(bgs.length === 2 * (fills.length + 1),
      "textOnFills: a fill was not laid on both backgrounds", bgs.length)
    var out = Palette.readableOnAll(bgs, [c.r, c.g, c.b], Theme.values.textContrast)
    console.assert(out.length === 3, "textOnFills: channels, wants 3", out.length)

    return Qt.rgba(out[0], out[1], out[2], 1)
  }

  // c conditioned for text on panelFill over any backdrop: a white or black glyph showing through is the worst case
  function textOnOverlay(c) {
    const through = 1 - Style.translucency.shell
    console.assert(through >= 0, "textOnOverlay: the panel is more than opaque", through)
    console.assert(through < 1, "textOnOverlay: the panel has no fill", through)
    const text = textOnFill(textOnFill(c, Qt.rgba(1, 1, 1, through)), Qt.rgba(0, 0, 0, through))
    console.assert(text.a === 1, "textOnOverlay: translucent text", text)
    return text
  }

  function surfaceOf(bg, amount) {
    console.assert(amount > 0, "surfaceOf: a surface level with its background", amount)
    console.assert(amount < 1, "surfaceOf: a lift past the whole value range", amount)
    const raised = Qt.color(Palette.rgbToHex(Palette.shade([bg.r, bg.g, bg.b], amount, Theme.values.lightLuminance), "#"))
    console.assert(raised.a === 1, "surfaceOf: a translucent surface", raised)
    return raised
  }

  // raw is colors.json text or its parsed object; a role it lacks keeps the current colour
  function conditionPalette(raw) {
    var parsed = typeof raw === "string" ? JSON.parse(raw || "{}") : (raw || {})
    var hex = {}
    for (const role of ["background", "foreground", "accent", "urgent", "muted"])
      hex[role] = Palette.rgbToHex([root[role].r, root[role].g, root[role].b], "#")
    console.assert(Object.values(hex).every(value => /^#[0-9A-F]{6}$/.test(value)),
      "conditionPalette: a current colour is no fallback", JSON.stringify(hex))
    var p = Palette.conditionPalette(parsed, hex, Object.assign({}, Theme.values, {
      "urgentRed": Palette.rgbToHex([root.liveBase.r, root.liveBase.g, root.liveBase.b], "#"),
      "accent2Contrast": root.accent2Contrast,
      "urgentMinApart": root.urgentMinApart,
      "urgentMaxTurn": root.urgentMaxTurn,
      "surfaceLift": root.surfaceLift
    }))
    var out = { "verdict": p.verdict }
    console.assert(p.verdict === "OK" || p.verdict === "LOW", "conditionPalette: no such verdict", p.verdict)
    for (const role of root.paletteRoles.concat(["surface"])) out[role] = Qt.color(p[role])

    console.assert(Object.keys(out).length === root.paletteRoles.length + 2,
      "conditionPalette: roles, wants each of them, the surface and the verdict", Object.keys(out))
    return out
  }

  function assign(p, announce) {
    console.assert(root.paletteRoles.every(role => p[role] !== undefined),
      "assign: a role has no colour", Object.keys(p))
    console.assert(typeof announce === "boolean", "assign: announce is no boolean but", announce)
    var changed = !Qt.colorEqual(p.background, background) || !Qt.colorEqual(p.accent, accent)
    for (const role of root.paletteRoles) root[role] = p[role]
    if (announce && changed) paletteSynced(p)
  }

  function applyColors(raw) {
    console.assert(raw === undefined || typeof raw === "string", "applyColors: takes the file's text, not", raw)
    var fromFile = raw !== undefined
    var source = fromFile ? (raw || "") : rawColors

    try {
      const p = conditionPalette(source)
      if (fromFile) rawColors = source
      console.assert(rawColors === source, "applyColors: the palette shown is not the one kept")
      if (fromFile && root.animatePalette && root.syncHold) {
        pendingPalette = p
        console.assert(holdTimer.running, "applyColors: nothing ends the hold on the new palette")
        return
      }
      assign(p, fromFile && root.animatePalette)
      if (!root.animatePalette) Qt.callLater(function() { root.animatePalette = true })
    } catch (e) {
      console.warn("colors.json parse failed:", e)
    }
  }

  onSyncHoldChanged: {
    if (syncHold) {
      holdTimer.restart()
      return
    }

    holdTimer.stop()
    if (!pendingPalette) return
    var p = pendingPalette
    pendingPalette = null
    assign(p, true)
  }

  readonly property bool paletteFades: animatePalette && Style.motion.enabled
  // the curve of the wallpaper reveal (plugins/background/Background.qml), which the palette change rides on
  component PaletteFade: ColorAnimation { duration: Theme.values.transitionMs; easing.type: Easing.InOutCubic }
  Behavior on foreground { enabled: root.paletteFades; PaletteFade {} }
  Behavior on background { enabled: root.paletteFades; PaletteFade {} }
  Behavior on accent { enabled: root.paletteFades; PaletteFade {} }
  Behavior on accentText { enabled: root.paletteFades; PaletteFade {} }
  Behavior on textDim { enabled: root.paletteFades; PaletteFade {} }
  Behavior on accent2 { enabled: root.paletteFades; PaletteFade {} }
  Behavior on urgent { enabled: root.paletteFades; PaletteFade {} }
  Behavior on muted { enabled: root.paletteFades; PaletteFade {} }
  Behavior on ok { enabled: root.paletteFades; PaletteFade {} }
  Behavior on warn { enabled: root.paletteFades; PaletteFade {} }
  Behavior on severe { enabled: root.paletteFades; PaletteFade {} }
  Behavior on live { enabled: root.paletteFades; PaletteFade {} }
  Behavior on urgentText { enabled: root.paletteFades; PaletteFade {} }
  Behavior on warnText { enabled: root.paletteFades; PaletteFade {} }
  Behavior on okText { enabled: root.paletteFades; PaletteFade {} }
}
