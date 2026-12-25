.pragma library

var ICONS = {
  "volume-muted": "\u{f026}",
  "volume": "\u{f028}",
  "microphone-muted": "\u{f131}",
  "microphone": "\u{f130}",
  "brightness": "\u{f042}",
  "keyboard-backlight-off": "\u{f0310}",
  "keyboard-backlight": "\u{f030c}",
  "launch": "\u{f14de}",
  "media-play": "\u{f04b}",
  "media-pause": "\u{f04c}",
  "media-next": "\u{f051}",
  "media-previous": "\u{f048}",
  "media-stop": "\u{f04d}"
}

// the progress row reserves this glyph's width, so the bar does not shift between icons
var widestIcon = ICONS["volume"]
var MAX_DEFAULT = 100
var DURATION_DEFAULT_MS = 1200

// a known name maps to its glyph, any other text is the glyph itself
function iconFor(name) {
  var glyph = ICONS[String(name || "").toLowerCase()] || name || "\u{f0e7}"
  console.assert(glyph !== "", "iconFor: an icon renders empty", name)
  return glyph
}

function integerOr(value, fallback) {
  console.assert(Number.isInteger(fallback), "integerOr: the fallback is no integer", fallback)
  var parsed = parseInt(value, 10)
  var integer = isNaN(parsed) ? fallback : parsed
  console.assert(!isNaN(integer), "integerOr: no number comes out", value)
  return integer
}

// shown state for a payload {icon, message, value, max, progressText, duration}; a message wins over a value
function stateFor(payload) {
  console.assert(!!payload, "stateFor: no payload to show")
  var maxValue = Math.max(1, integerOr(payload.max, MAX_DEFAULT))
  var message = String(payload.message || "")
  var parsedValue = parseInt(payload.value, 10)
  var hasProgress = !isNaN(parsedValue) && message === ""
  var value = hasProgress ? Math.max(0, Math.min(maxValue, parsedValue)) : 0
  var shown = {
    maxValue: maxValue,
    hasProgress: hasProgress,
    value: value,
    message: message || (hasProgress ? String(payload.progressText || Math.round(value * 100 / maxValue) + "%") : ""),
    icon: iconFor(payload.icon),
    duration: Math.max(0, integerOr(payload.duration, DURATION_DEFAULT_MS))
  }
  console.assert(shown.value <= shown.maxValue, "stateFor: the value passes its maximum", shown.value)
  console.assert(shown.hasProgress || shown.value === 0, "stateFor: a message kept a value", shown.value)
  console.assert(!shown.hasProgress || shown.message !== "", "stateFor: a progress row has no text")
  console.assert(shown.duration >= 0, "stateFor: the duration is no time", shown.duration)
  return shown
}
