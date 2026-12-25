.pragma library

function layoutBriefs(text) {
  console.assert(typeof text !== "object" || text === null, "layoutBriefs: takes xkbcli's text, not", text)
  var briefs = {}
  var brief = ""

  String(text || "").split("\n").forEach(function (line) {
    if (/^\s*- /.test(line)) brief = ""

    var field = line.match(/^  (brief|description): (.*)$/)
    if (!field) return

    if (field[1] === "brief") {
      brief = field[2].replace(/^'|'$/g, "")
    } else if (brief) {
      briefs[field[2]] = brief
      brief = ""
    }
  })

  console.assert(Object.keys(briefs).every(function (key) { return briefs[key] !== "" }),
    "layoutBriefs: a layout with an empty brief")
  return briefs
}

function shortLabel(description, briefs) {
  console.assert(!description || typeof description === "string", "shortLabel: takes a layout's name, not", description)
  console.assert(!briefs || typeof briefs === "object", "shortLabel: the briefs are no map", briefs)
  if (!description) return ""

  var brief = (briefs || {})[description]
  var label = typeof brief === "string" && brief ? brief.split("-")[0] : description.split(/\s+/)[0]
  return label.substring(0, 3).toUpperCase()
}

function eventKeyboardName(event) {
  console.assert(event !== undefined, "eventKeyboardName: no event")
  var parts

  try {
    if (event && event.parse) parts = event.parse(2)
  } catch (error) {
    // an event parse() refuses still has its raw data, split below
  }

  if (!parts) parts = String(event && event.data ? event.data : "").split(",")

  console.assert(typeof parts !== "string", "eventKeyboardName: the event's data is not split", parts)
  var name = String(parts[0] || "")
  return isTypedKeyboard(name) ? name : ""
}

var UNTYPED_KEYBOARDS = new RegExp([
  "^(hl-virtual-keyboard|power-button|sleep-button|lid-switch|video-bus)", "-(consumer|system)-control",
  "mouse", "microphone", "speaker", "headset", "yubikey", "hotkeys", "extra-buttons"
].join("|"))

function isTypedKeyboard(name) {
  console.assert(typeof name !== "object" || name === null,
    "isTypedKeyboard: takes a keyboard's name, not the keyboard", name)
  console.assert(!UNTYPED_KEYBOARDS.global, "isTypedKeyboard: a global pattern remembers its last hit", name)
  return !UNTYPED_KEYBOARDS.test(String(name || ""))
}

function selectKeyboard(typed, namedByEvent) {
  console.assert(!typed || typeof typed !== "string", "selectKeyboard: takes the keyboards, not a name", typed)
  console.assert(!namedByEvent || typeof namedByEvent === "string",
    "selectKeyboard: takes a keyboard's name, not", namedByEvent)
  var keyboards = typed || []

  return keyboards.find(function (keyboard) {
    return keyboard.name === namedByEvent
  }) || keyboards.reduce(function (furthest, keyboard) {
    return layoutIndex(keyboard) > layoutIndex(furthest) ? keyboard : furthest
  }, keyboards[0])
}

function layoutIndex(keyboard) {
  console.assert(!keyboard || typeof keyboard === "object", "layoutIndex: takes the keyboard, not its name", keyboard)
  console.assert(!keyboard || typeof keyboard.active_layout_index !== "string",
    "layoutIndex: an index that sorts as text", keyboard && keyboard.name)
  return (keyboard && keyboard.active_layout_index) || 0
}
