pragma Singleton
import QtQuick
import Quickshell
import "Palette.js" as Palette

QtObject {
  id: root
  readonly property string path: Quickshell.shellDir + "/theme.json"
  // the font is a theme input beside the palette (configs/core/wallust/scripts/font.nu), set by a theme or toggle-font
  readonly property string fontPath: Paths.wal + "/font.json"
  readonly property string fontFamilyDefault: "Kode Mono"
  readonly property int fontSizeDefault: 13
  // no text in the shell is set smaller: below it the glyphs lose their counters on a 1.0 scale panel
  readonly property int fontSizeMin: 11
  readonly property int fontSizeMax: 32
  // every theme.json knob: [section, default, min, max, integer]; a missing or invalid key takes the default, which for
  // an fx knob is its option's default in mod.nu
  readonly property var knobs: ({
    "backgroundValueMin": ["palette", Palette.BG_VALUE_MIN, 0, 1],
    "backgroundValueMax": ["palette", Palette.BG_VALUE_MAX, 0, 1],
    "lightLuminance": ["palette", Palette.LIGHT_LUMINANCE, 0, 1],
    "foregroundContrast": ["palette", Palette.FOREGROUND_RATIO, 1, 21],
    "accentMinSaturation": ["palette", Palette.ACCENT_SATURATION_MIN, 0, 1],
    "accentMinValue": ["palette", Palette.ACCENT_VALUE_MIN, 0, 1],
    "accentContrast": ["palette", 3, 1, 21],
    "textContrast": ["palette", Palette.TEXT_RATIO, 1, 21],
    "urgentMinSaturation": ["palette", 0.55, 0, 1],
    "urgentMinValue": ["palette", 0.55, 0, 1],
    "urgentContrast": ["palette", 3, 1, 21],
    "semanticContrast": ["palette", 3, 1, 21],
    "mutedContrast": ["palette", 1.9, 1, 21],
    "transitionMs": ["palette", 600, 0, 5000, true],
    "glowStrength": ["fx", 0.12, 0, 1],
    "scanlineOpacity": ["fx", 0, 0, 0.3],
    "scanlineSpacing": ["fx", 3, 2, 8, true],
    "matrixRain": ["fx", 0.5, 0, 1],
    // desktop/hyprland's glass_opacity (with the lift for an unblurred shell), added to the shell's glass
    "opacityBoost": ["fx", 0, 0, 0.4]
  })
  // the knobs as theme.json sets them, plus fx.cornerBrackets
  property var values: knobValues({})
  property string fontFamily: fontFamilyDefault
  property int fontSize: fontSizeDefault
  property int revision: 0
  readonly property int reloadDelayMs: 80
  property WatchedFile file: WatchedFile {
    path: root.path
    settleMs: root.reloadDelayMs
    onLoaded: root.apply(text())
  }

  property WatchedFile fontFile: WatchedFile {
    path: root.fontPath
    settleMs: root.reloadDelayMs
    onLoaded: root.applyFont(text())
    onLoadFailed: root.applyFont("{}")
  }

  function clampNumber(value, fallback, min, max) {
    console.assert(min < max, "clampNumber: an empty range", min, max)
    console.assert(fallback >= min, "clampNumber: the fallback lies below the range", fallback, min)
    console.assert(fallback <= max, "clampNumber: the fallback lies above the range", fallback, max)
    var n = Number(value)
    if (!isFinite(n)) return fallback
    return Math.max(min, Math.min(max, n))
  }

  function knobValues(parsed) {
    var out = {}

    for (const key in knobs) {
      const [section, fallback, min, max, integer] = knobs[key]
      const n = clampNumber((parsed[section] || {})[key], fallback, min, max)
      out[key] = integer ? Math.round(n) : n
    }

    out.backgroundValueMax = Math.max(out.backgroundValueMin, out.backgroundValueMax)
    const brackets = (parsed.fx || {}).cornerBrackets
    out.cornerBrackets = brackets === undefined || !!brackets

    console.assert(Object.keys(out).length === Object.keys(knobs).length + 1,
      "knobValues: knobs, wants each of them and the brackets", Object.keys(out))
    console.assert(Number.isInteger(out.transitionMs), "knobValues: a fade of a broken millisecond", out.transitionMs)
    return out
  }

  function applyFont(raw) {
    var font
    try {
      font = JSON.parse(raw || "{}")
    } catch (e) {
      console.warn("font.json parse failed, keeping previous font:", e)
      return
    }
    if (!Util.isPlainObject(font)) {
      console.warn("font.json is not an object, keeping previous font")
      return
    }
    fontFamily = (typeof font.family === "string" && font.family.trim().length > 0) ? font.family.trim() : fontFamilyDefault
    fontSize = Math.round(clampNumber(font.size, fontSizeDefault, fontSizeMin, fontSizeMax))
    console.assert(fontFamily !== "", "applyFont: no font family")
    console.assert(fontSize >= fontSizeMin, "applyFont: text below the smallest size", fontSize)
    revision++
  }

  function apply(raw) {
    console.assert(typeof raw === "string", "apply: takes the file's text, not", raw)
    if (!String(raw || "").trim()) return
    var parsed
    try {
      parsed = JSON.parse(raw || "{}")
    } catch (e) {
      console.warn("theme.json parse failed, keeping previous theme:", e)
      return
    }

    if (!Util.isPlainObject(parsed)) {
      console.warn("theme.json is not an object, keeping previous theme")
      return
    }

    values = knobValues(parsed)
    revision++
  }
}
