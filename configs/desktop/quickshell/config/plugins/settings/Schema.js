.pragma library

// the machine's platform file, which dot set --json lists beside the modules and dot set takes as platform.<key>
const machineId = "platform"
const machineLabel = "MACHINE"
const togglesId = ":toggles"
const togglesLabel = "QUICK TOGGLES"
const systemId = ":system"
const systemLabel = "SYSTEM"
// this group's options from every module (glass, blur, shadows, the shell's effects, grading) share one section
const appearanceId = ":appearance"
const appearanceLabel = "APPEARANCE"
const appearanceGroup = "appearance"
// a group's modules with nothing to set but their enable, folded into one section of a row each
const modulesId = ":modules/"
const modulesLabel = "modules"
const enableKey = "enable"
// the group listed first, after the modules outside any group
const groupFirst = "desktop"
// what the window runs of dot itself; a terminal one may ask for sudo, a key touch or package removals
const systemActions = [
  { name: "update", detail: "dot sync", args: ["sync"], terminal: true },
  { name: "apply", detail: "dot apply --user", args: ["apply", "--user"], terminal: false },
  { name: "apply system", detail: "dot apply --system", args: ["apply", "--system"], terminal: true },
  { name: "packages", detail: "dot apply --packages", args: ["apply", "--packages"], terminal: true }
]
// shell panels the window opens, under their keys (hyprland_keybindings.lua); words: what a newcomer searches by;
// an ipc one needs the shell running, so the standalone window (settings-only.qml) leaves it out
const launchers = [
  { name: "keybinds", detail: "SUPER+F1", words: ["keybindings", "shortcuts", "hotkeys", "keys", "help"],
    ipc: ["appsearch", "openWith", "? "] },
  { name: "wallpaper", detail: "SUPER+CTRL+W", words: ["wallpapers", "background"], bin: ["qs-wallpaper-picker"] },
  { name: "theme", detail: "SUPER+SHIFT+W", words: ["themes", "colors", "palette"], bin: ["qs-wallpaper-picker", "--themes"] }
]
const driftChoices = ["adopt", "reset"]
const segmentedMax = 4
const choicePageSize = 30
// a platform key's packages waits for dot apply --packages, its apply for a whole dot apply
const applyOrder = ["live", "packages", "relink", "apply", "relogin", "reboot"]
// what an apply costs past the next dot apply, the only ones a row tags
const applyCosts = ["packages", "apply", "relogin", "reboot"]
// the options layers dot set writes, as the window names them: the platform's file or the profile's
const layerLabels = { platform: "this machine", profile: "everywhere" }
const filesizeUnits = { "": 1, b: 1, kb: 1e3, mb: 1e6, gb: 1e9, tb: 1e12, kib: 1024, mib: 1048576, gib: 1073741824, tib: 1099511627776 }
// a search phrase also searched as what the options call it: a newcomer's word the labels and docs never use
const synonyms = {
  "caps lock": "nocaps", "timeout": "idle", "startup": "autostart", "printer": "printing", "glass": "opacity",
  "transparency": "opacity", "trackpad": "touchpad", "screensaver": "idle", "resolution": "monitors"
}
// a field's share of a term's score: labels and keys whole, module less, docs less, enum values and states least
const weights = { name: 1, context: 0.6, prose: 0.5, value: 0.25 }
// how loosely a term may fit, tried in turn until one finds anything: from a word's start, inside a word, then as
// scattered letters of a name; so "lock" never lists clock_zones while lock_screen fits
const levelWord = 0
const levelInside = 1
const levelFuzzy = 2
// scattered letters may skip at most this many per letter after the first, so "dpi" fits no "desktop_quotes_file"
const fuzzyGaps = 3
const filesizeShown = [["TiB", 1099511627776], ["GiB", 1073741824], ["MiB", 1048576], ["KiB", 1024]]
// the monitors editor: the hyprland module's SCALES up to 2 (1.666667 divides a 4k mode, which 1.67 does not, shown as
// 1.67 as Display.qml does), the named modes hl.monitor takes besides an output's own, and vrr's values as the
// hyprland module's vrr option names them (VRR_MODES)
const monitorScales = [1, 1.25, 1.5, 1.666667, 2]
const monitorScaleLabels = { "1.666667": "1.67" }
const monitorScaleTolerance = 0.01
const monitorModesNamed = ["preferred", "highrr", "highres"]
const monitorPositionPattern = "^(auto(-(left|right|up|down))?|-?\\d+x-?\\d+)$"
const monitorVrr = ["off", "on", "fullscreen", "fullscreen_games"]
// the toggle whose job the monitors editor does, left out of the window's toggles while the editor shows
const displayToggle = "monitor-scale"

// what the tables above rely on of each other, checked once as the script loads
console.assert(new Set([machineId, togglesId, systemId, appearanceId, modulesId]).size === 5, "Schema: two sections share an id")
console.assert([togglesId, systemId, appearanceId, modulesId].every(function (id) { return id.charAt(0) === ":" }),
  "Schema: a section id a module could have")
console.assert(new Set(systemActions.map(function (a) { return a.name })).size === systemActions.length, "Schema: two actions share a name")
console.assert(systemActions[0].name === "update", "Schema: CTRL+SHIFT+U runs another action", systemActions[0].name)
console.assert(new Set(launchers.map(function (l) { return l.name })).size === launchers.length, "Schema: two launchers share a name")
console.assert(launchers.every(function (l) { return !l.ipc !== !l.bin }), "Schema: a launcher opens either a panel or a command")
console.assert(applyCosts.every(function (cost) { return applyOrder.indexOf(cost) >= 0 }), "Schema: a cost no apply has", applyCosts)
console.assert(applyOrder[0] === "live", "Schema: something is cheaper than live", applyOrder[0])
console.assert(weights.name > weights.context, "Schema: a module outranks its option's own name", weights.context)
console.assert(weights.context > weights.prose, "Schema: a doc outranks the module", weights.prose)
console.assert(weights.prose > weights.value, "Schema: a value outranks the doc", weights.value)
console.assert(levelWord < levelInside, "Schema: a loose fit is tried first", levelInside)
console.assert(levelInside < levelFuzzy, "Schema: scattered letters are tried before whole words", levelFuzzy)
console.assert(Object.keys(synonyms).every(function (key) { return key === key.toLowerCase() }), "Schema: a synonym in upper case never matches")
console.assert(Object.values(synonyms).every(function (word) { return !(word in synonyms) }), "Schema: a synonym of a synonym")
console.assert(filesizeShown.every(function (u, i) { return i === 0 || u[1] < filesizeShown[i - 1][1] }), "Schema: a small unit is tried first")
console.assert(filesizeShown.every(function (u) { return filesizeUnits[u[0].toLowerCase()] === u[1] }), "Schema: a shown size reads back as another")
console.assert(monitorScales.every(function (s, i) { return i === 0 || s - monitorScales[i - 1] > 2 * monitorScaleTolerance }),
  "Schema: two scales are too close to tell apart", monitorScales)
console.assert(Object.keys(monitorScaleLabels).every(function (s) { return monitorScales.indexOf(Number(s)) >= 0 }),
  "Schema: a label of no scale", Object.keys(monitorScaleLabels))
console.assert(new Set(monitorVrr).size === monitorVrr.length, "Schema: two vrr modes share a name", monitorVrr)
console.assert(segmentedMax < choicePageSize, "Schema: choices shown in a row fill more than a page", segmentedMax)

function typeOf(option) {
  var type = String(option.type || "").replace(/\?$/, "")
  console.assert(!!option, "typeOf: no option")
  console.assert((option.choices || []).length === 0 || !/^(bool|filesize)$/.test(type), "typeOf: choices on a type that cannot take them", type)
  console.assert(!option.ordered || /^list</.test(type) || (option.choices || []).length === 0, "typeOf: an order on a value that is no list", type)
  if (option.fixed) return "fixed"
  if ((option.outputs || []).length > 0) return "display"
  // an ordered list is a sequence: a pick appends, and may repeat (a bar's separators)
  if ((option.choices || []).length > 0) return !/^list</.test(type) ? "enum" : option.ordered ? "sequence" : "multi"
  if (["bool", "int", "float", "path", "string", "filesize"].indexOf(type) >= 0) return type
  if (/^list<(string|path|int|float)>$/.test(type)) return "list"
  return "json"
}

// a mode as hl.monitor takes it, <w>x<h>@<hz> without trailing zeros (toggle-monitor-scale.nu's mode-normalize)
function modeNormalize(mode) {
  console.assert(mode !== undefined, "modeNormalize: no mode")
  var parsed = String(mode).match(/^(\d+)x(\d+)@(\d+(?:\.\d+)?)(?:Hz)?$/)
  return parsed ? parsed[1] + "x" + parsed[2] + "@" + String(Number(parsed[3])) : String(mode)
}

// one output of hyprctl monitors all -j as the monitors editor reads it
function outputNormalize(output) {
  console.assert(!!output.name, "outputNormalize: an output without its name")
  console.assert(isFinite(Number(output.scale)), "outputNormalize: a scale that is no number", output.scale)
  var modes = monitorModesNamed.slice()
  ;(output.availableModes || []).map(modeNormalize).forEach(function (m) { if (modes.indexOf(m) < 0) modes.push(m) })
  console.assert(new Set(modes).size === modes.length, "outputNormalize: a mode is offered twice", modes.length)
  return {
    name: String(output.name), description: String(output.description || ""), disabled: output.disabled === true,
    mode: modeNormalize(output.width + "x" + output.height + "@" + output.refreshRate),
    position: output.x + "x" + output.y, scale: Number(output.scale), modes: modes
  }
}

// outputs: hyprctl's connected outputs, which give the monitors editor its rows and main_monitor its choices
function optionNormalize(option, outputs, vrrDefault) {
  console.assert(option.nuType === undefined, "optionNormalize: normalized twice, which loses nu's own type", option.key)
  console.assert(outputs.every(function (o) { return Array.isArray(o.modes) }), "optionNormalize: an output as hyprctl prints it", outputs.length)
  var out = Object.assign({}, option, { nuType: option.type })
  if (outputs.length > 0 && option.editor === "outputs") {
    let names = outputs.map(function (o) { return o.name })
    out.choices = option.value && names.indexOf(option.value) < 0 ? names.concat([option.value]) : names
  }
  if (outputs.length > 0 && option.editor === "monitors") Object.assign(out, { outputs: outputs, vrrDefault: vrrDefault })
  out.type = typeOf(out)
  console.assert(out.type !== "display" || out.vrrDefault >= 0, "optionNormalize: the editor lacks its vrr default", out.vrrDefault)
  console.assert(out.type !== "enum" || out.choices.length > 0, "optionNormalize: a choice of nothing", out.key)
  return out
}

function moduleNormalize(module, outputs) {
  console.assert(!!module.name, "moduleNormalize: a module without its name")
  var live = (outputs || []).map(outputNormalize)
  var vrr = (module.options || []).find(function (o) { return o.key === "vrr" })
  var vrrDefault = Math.max(0, vrr ? monitorVrr.indexOf(vrr.value) : 0)
  console.assert(vrrDefault < monitorVrr.length, "moduleNormalize: no such vrr mode", vrrDefault)
  return Object.assign({}, module, {
    options: (module.options || []).map(function (o) { return optionNormalize(o, live, vrrDefault) })
  })
}

// reset drops the value from the layer that holds it; one held in both drops from the profile, the platform's shows
function resettable(option) {
  console.assert(!!option.type, "resettable: the option was not normalized", option.key)
  console.assert(!option.layers || option.layers.every(function (l) { return l in layerLabels }), "resettable: no such layer", option.layers)
  if (option.type === "fixed" || option.parentId) return false
  if (option.layers) return option.layers.length > 0
  return option.source === (option.scope === "machine" ? "platform" : "profile")
}

function resetLayer(option) {
  console.assert(option.scope === "machine" || option.scope === "user", "resetLayer: no such scope", option.scope)
  console.assert(!option.toggle, "resetLayer: a toggle's option is in no layer", option.toggle)
  return option.scope === "machine" || option.source === "platform" ? "platform" : "profile"
}

// a user option goes where its value sits, a new one everywhere; store: dot set --json's machine_store
function targetable(option, store) {
  console.assert(!store || ["file", "root", "none"].indexOf(store) >= 0, "targetable: no such store", store)
  console.assert(!(option.toggle && option.parentId), "targetable: an option of a toggle and of an output", option.key)
  return option.scope === "user" && option.type !== "fixed" && !option.toggle && !option.parentId && !!store && store !== "none"
}

function targetDefault(option) {
  if (option.scope === "machine") return "platform"
  var layers = option.layers || []
  console.assert(layers.every(function (l) { return l in layerLabels }), "targetDefault: no such layer", layers)
  console.assert(!option.toggle, "targetDefault: a toggle's option is in no layer", option.toggle)
  return layers.indexOf("platform") >= 0 && layers.indexOf("profile") < 0 ? "platform" : "profile"
}

// a target other than where the value sits moves it there
function moves(option, target) {
  console.assert(option.scope !== "user" || target in layerLabels, "moves: no such layer", target)
  console.assert(!option.toggle, "moves: a toggle's option is in no layer", option.toggle)
  return option.scope === "user" && (option.layers || []).length > 0 && option.source !== target
}

function quote(argument) {
  console.assert(String(argument).indexOf("\0") < 0, "quote: a NUL ends the argument early")
  console.assert(argument !== undefined, "quote: sh would read the word undefined")
  return "'" + String(argument).replace(/'/g, "'\\''") + "'"
}

// steps run in turn, each going on past a waiting system part (3), which the chain then ends with
function chained(steps) {
  console.assert(steps.length > 0, "chained: nothing to run")
  console.assert(steps.every(function (argv) { return argv.length > 0 }), "chained: an empty step, which sh takes for a syntax error", steps.length)
  if (steps.length === 1) return steps[0]
  var step = function (argv) {
    return argv.map(quote).join(" ") + "; r=$?; [ $r -eq 3 ] && s=3; [ $r -eq 0 ] || [ $r -eq 3 ] || exit $r"
  }
  return ["sh", "-c", "s=0; " + steps.map(step).join("; ") + "; exit $s"]
}

function layerFlags(layer) {
  console.assert(layer in layerLabels, "layerFlags: no such layer", layer)
  return layer === "platform" ? ["--machine", "--no-system"] : []
}

// the dot set for a pending entry ({value, option, target, reset}): a user option lands on its target and leaves the
// other layer, so a value set for this machine is not hidden by the profile's, and one set everywhere is not kept twice
function setSteps(dot, id, entry) {
  console.assert(id.charAt(0) !== ":", "setSteps: a row of the window's own, no option of dot", id)
  console.assert(!entry.option.toggle, "setSteps: a toggle's option goes through its script", id)
  console.assert(!entry.option.parentId, "setSteps: an output's field is part of the monitors option", id)
  var option = entry.option
  if (entry.reset) return [[dot, "set", "--default"].concat(layerFlags(resetLayer(option)), ["--", id])]
  var target = option.scope === "machine" ? "platform" : entry.target || targetDefault(option)
  var steps = [[dot, "set"].concat(layerFlags(target), ["--", id, encode(option, entry.value)])]
  console.assert(target in layerLabels, "setSteps: no such layer", target)
  console.assert(!option.fixed, "setSteps: a read-only option is set", id)
  if (option.scope !== "user") return steps
  ;(option.layers || []).filter(function (l) { return l !== target }).forEach(function (l) {
    steps.push([dot, "set", "--default"].concat(layerFlags(l), ["--", id]))
  })
  return steps
}

function setCommand(dot, id, entry) {
  var command = chained(setSteps(dot, id, entry))
  console.assert(command.length > 1, "setCommand: no command to run", command.length)
  console.assert(command.every(function (word) { return typeof word === "string" }), "setCommand: an argument that is no text", id)
  return command
}

function setTouchesMachine(dot, id, entry) {
  console.assert(entry.reset || entry.option.scope !== "machine" || !entry.target || entry.target === "platform",
    "setTouchesMachine: a machine option aimed at the profile", id)
  return setSteps(dot, id, entry).some(function (argv) { return argv.indexOf("--machine") >= 0 })
}

function notes(text) {
  return String(text || "").split("\n").filter(function (l) { return /(^|: )note: /.test(l) })
    .map(function (l) { return l.slice(l.indexOf("note:") + "note:".length).trim() })
}

function optionId(module, option) {
  console.assert(!!module.name, "optionId: the module has no name", option.key)
  console.assert(!!option.key, "optionId: the option has no key", module.name)
  return module.name + "." + option.key
}

function equal(a, b) { return JSON.stringify(a) === JSON.stringify(b) }

function moduleLabel(module) {
  console.assert(!!module.name, "moduleLabel: the module has no name", module.label)
  return module.label || module.name
}

function segmented(option) { return option.type === "enum" && (option.choices || []).length <= segmentedMax }

// a term's fit in a field of fields(), -1 for none; fuzzy letters stay in one word from its first letter, so "light"
// never fits "playwright"
function termScore(term, field, level) {
  console.assert(term !== "", "termScore: an empty term fits everywhere and never ends")
  console.assert(level <= levelFuzzy, "termScore: no such level", level)
  var hay = field.hay
  if (hay === term) return 4000
  var inside = -1
  for (let at = hay.indexOf(term); at >= 0; at = hay.indexOf(term, at + 1)) {
    if (at === 0 || /[^a-z0-9]/.test(hay[at - 1])) return 3000 - Math.min(at, 500)
    if (inside < 0) inside = 2000 - Math.min(at, 500)
  }
  if (inside >= 0) return level >= levelInside ? inside : -1
  if (level < levelFuzzy) return -1
  if (!field.words) field.words = hay.split(/([\s\/.]+)/)
  var best = -1
  var offset = 0
  for (let w = 0; w < field.words.length; offset += field.words[w].length, w++) {
    let word = field.words[w]
    if (word[0] !== term[0]) continue
    let gaps = 0
    let last = 0
    for (let i = 1; i < term.length && last >= 0; i++) {
      let next = word.indexOf(term[i], last + 1)
      if (next >= 0) gaps += next - last - 1
      last = next
    }
    if (last >= 0 && gaps <= fuzzyGaps * (term.length - 1)) best = Math.max(best, Math.max(1, 1000 - gaps * 10 - Math.min(offset, 500)))
  }
  console.assert(best < 0 || best <= 1000, "termScore: scattered letters outrank a word", best)
  return best
}

// fields by kind, each lowercased once (its words split on the first fuzzy look): only names fit as scattered letters,
// which fit nearly any sentence
function fields(names, context, prose, values) {
  console.assert(names.length > 0, "fields: nothing to find it by")
  var out = []
  var add = function (list, weight, name) {
    (list || []).forEach(function (t) {
      out.push({ hay: String(t === undefined || t === null ? "" : t).toLowerCase(), weight: weight, name: name, words: null })
    })
  }
  add(names, weights.name, true)
  add(context, weights.context, false)
  add(prose, weights.prose, false)
  add(values, weights.value, false)
  var found = out
  console.assert(found.every(function (f) { return f.weight > 0 }), "fields: a hit there would count nothing", found.length)
  return found
}

// an option's or toggle's fields by id, built on its first search and kept while that id holds the same object (a
// reload makes new ones): a keystroke scores every option, and building them anew each time cost most of a search;
// a Map, since V4 crashes on a WeakMap held by a library script
const fieldsKept = new Map()

function fieldsOf(id, item, build) {
  console.assert(typeof build === "function", "fieldsOf: no way to build them", id)
  console.assert(!!item, "fieldsOf: no item to keep them for", id)
  var kept = fieldsKept.get(id)
  if (kept && kept.item === item) return kept.list
  var list = build()
  console.assert(list.length > 0, "fieldsOf: nothing to find it by", id)
  fieldsKept.set(id, { item: item, list: list })
  return list
}

const synonymPhrases = Object.keys(synonyms).map(function (key) { return [new RegExp("(^|\\s)" + key + "(?=\\s|$)"), "$1" + synonyms[key]] })

// a needle's terms: needle, then needle with each synonym phrase in it replaced, whole words only, each split in terms
function termForms(needle) {
  console.assert(typeof needle === "string", "termForms: the search is no text", typeof needle)
  var out = [String(needle).toLowerCase().trim()]
  synonymPhrases.forEach(function (p) {
    out = out.concat(out.filter(function (v) { return p[0].test(v) }).map(function (v) { return v.replace(p[0], p[1]) }))
  })
  var forms = out.map(function (v) { return v.split(/\s+/).filter(function (t) { return t !== "" }) })
  console.assert(forms.length <= Math.pow(2, synonymPhrases.length), "termForms: more variants than the synonyms make", forms.length)
  console.assert(forms.every(function (terms) { return terms.indexOf("") < 0 }), "termForms: an empty term fits everywhere", forms.length)
  return forms
}

// summed best weighted scores when every term fits a field (needle or a synonym variant), else -1; needle: a string or
// its termForms(), which a search makes once for every option; level: how loosely, the loosest unless given
function matchScore(needle, list, level) {
  var loosest = level === undefined ? levelFuzzy : level
  var forms = Array.isArray(needle) ? needle : termForms(needle)
  var total = -1
  console.assert(loosest >= levelWord, "matchScore: no such level", loosest)
  console.assert(loosest <= levelFuzzy, "matchScore: no such level", loosest)
  console.assert(list.length > 0, "matchScore: nothing to search", forms.length)
  console.assert(forms.length > 0, "matchScore: no way to read the search")
  for (let v = 0; v < forms.length; v++) {
    let terms = forms[v]
    let sum = 0
    for (let t = 0; t < terms.length && sum >= 0; t++) {
      let best = -1
      for (let f = 0; f < list.length; f++) {
        let score = termScore(terms[t], list[f], list[f].name ? loosest : Math.min(loosest, levelInside))
        if (score >= 0) best = Math.max(best, score * list[f].weight)
      }
      sum = best < 0 ? -1 : sum + best
    }
    total = Math.max(total, sum)
  }
  return total
}

// an enum's values, as stored and as shown
function valueWords(option) {
  if (option.type !== "enum") return []
  var choices = option.choices || []
  var words = choices.map(function (c) { return String(c) }).concat(choices.map(function (c) { return choiceLabel(option, c) }))
  console.assert(words.every(function (word) { return word !== "undefined" }), "valueWords: a choice without its text", option.key)
  return words
}

function optionScore(needle, module, option, level) {
  console.assert(!!option.key, "optionScore: an option without its key", module.name)
  console.assert(!!module.name, "optionScore: a module without its name", option.key)
  var list = fieldsOf(module.name + "\n" + module.label + "\n" + option.key, option, function () {
    return fields([option.label, option.key, option.group], [module.name, module.label], [option.doc], valueWords(option))
  })
  return matchScore(needle, list, level)
}

// a multi-state toggle's states are searchable ("dark" finds the theme mode), a switch's off and on are not
function toggleScore(needle, toggle, level) {
  console.assert(!!toggle.name, "toggleScore: a toggle without its name", toggle.label)
  var list = fieldsOf(togglesId + "\n" + toggle.name, toggle, function () {
    return fields([toggle.label, toggle.name], [togglesLabel], [], toggleIsSwitch(toggle) ? [] : toggle.states || [])
  })
  return matchScore(needle, list, level)
}

function toggleOptionScore(needle, toggle, option, level) {
  console.assert(!!option.key, "toggleOptionScore: an option without its key", toggle.name)
  var list = fieldsOf(togglesId + "\n" + toggle.name + "\n" + option.key, option, function () {
    return fields([option.label, option.key], [toggle.name, togglesLabel], [option.doc], valueWords(option))
  })
  return matchScore(needle, list, level)
}

// the launchers that fit, each with its score
function launchEntries(needle, level, standalone) {
  var entries = launchers.filter(function (l) { return !(standalone && l.ipc) }).map(function (l) {
    var score = needle ? matchScore(needle, fields([l.name].concat(l.words), [togglesLabel], [l.detail]), level) : 0
    return Object.assign({ kind: "launch", id: togglesId + ".open." + l.name, score: score }, l)
  }).filter(function (l) { return l.score >= 0 })
  console.assert(entries.every(function (l) { return l.kind === "launch" }), "launchEntries: a launcher's own field hides the row's", entries.length)
  console.assert(entries.every(function (l) { return !standalone || !l.ipc }),
    "launchEntries: a panel of the shell offered without the shell", entries.length)
  return entries
}

function launchHeader() { return { kind: "header", id: "#" + togglesId + "/open", text: "open" } }

// QUICK TOGGLES: open rows first; plain toggles get their own header, else they read as part of "open"
function togglesJoined(open, rows) {
  console.assert(open.every(function (r) { return r.kind === "launch" }), "togglesJoined: a row that opens nothing among the open ones", open.length)
  var head = open.length > 0 ? [launchHeader()].concat(open) : []
  if (head.length > 0 && rows.length > 0 && rows[0].kind !== "header")
    rows = [{ kind: "header", id: "#" + togglesId + "/toggles", text: "toggles" }].concat(rows)
  var joined = head.concat(rows)
  console.assert(joined.length === 0 || joined[0].kind === "header" || open.length === 0,
    "togglesJoined: the open rows lack their header", joined.length)
  console.assert(new Set(joined.map(function (r) { return r.id })).size === joined.length, "togglesJoined: two rows share an id", joined.length)
  return joined
}

function machineTitle(machine) {
  console.assert(machine.name === machineId, "machineTitle: no machine but a module", machine.name)
  var host = (machine.options || []).find(function (o) { return o.key === "hostname" })
  var name = host && host.value ? host.value : machine.label && machine.label !== machineId ? machine.label : ""
  var title = name ? machineLabel + " :: " + name : machineLabel
  console.assert(title.indexOf("undefined") < 0, "machineTitle: the machine has no name to show", title)
  return title
}

function machineLabelled(machine) {
  var labelled = Object.assign({}, machine, { label: machineTitle(machine) })
  console.assert(labelled.options === machine.options, "machineLabelled: the copy lost its options", labelled.name)
  return labelled
}

function hits(list) {
  console.assert(list.every(function (r) { return !!r.kind }), "hits: a row without its kind", list.length)
  return list.some(function (r) { return r.kind !== "header" })
}

// scored once for sections() and rows(); the strictest level that finds anything wins ("dpi": Wine dpi, no
// scattered letters); standalone: the window runs without the shell, kept in the result for current() to score again
function search(modules, toggles, query, status, machine, standalone) {
  console.assert(typeof query === "string", "search: the search is no text", typeof query)
  console.assert(Array.isArray(modules), "search: the modules are no list", typeof modules)
  var needle = query.trim().toLowerCase()
  if (!needle) return { needle: "", level: levelFuzzy, standalone: standalone, open: launchEntries("", levelFuzzy, standalone) }
  var forms = termForms(needle)
  var scores = function (module, level) {
    return (module.options || []).map(function (o) { return optionScore(forms, module, o, level) })
  }
  var hit = function (s) { return s >= 0 }
  var out = null
  for (let level = levelWord; level <= levelFuzzy; level++) {
    let blocks = toggleBlocks(toggles, forms, level)
    out = {
      needle: needle,
      level: level,
      standalone: standalone,
      open: launchEntries(forms, level, standalone),
      toggleBlocks: blocks,
      toggles: blocksFlat(blocks),
      system: systemEntries(status, forms, level),
      machine: machine ? scores(machine, level) : [],
      modules: modules.map(function (m) { return scores(m, level) })
    }
    if (out.open.length > 0 || hits(out.toggles) || hits(out.system) || out.machine.some(hit)
      || out.modules.some(function (s) { return s.some(hit) })) break
  }
  console.assert(out !== null, "search: no level was tried", needle)
  console.assert(out.modules.every(function (s, i) { return s.length === (modules[i].options || []).length }),
    "search: an option without its score", needle)
  out.labelled = machine ? scores(machineLabelled(machine), out.level) : []
  console.assert(!machine || out.labelled.length === out.machine.length, "search: the title changed how many options there are", needle)
  return out
}

// A search() result fit for these modules: QML may re-evaluate sections() or rows() on a reloaded module list before
// the found binding catches up, and scores of the old list would index past its end
function current(found, modules, toggles, query, status, machine) {
  var fits = found && (!found.needle || (found.modules || []).length === modules.length)
  console.assert(!fits || Array.isArray(found.open), "current: a search without its open rows", found && found.needle)
  var result = fits ? found : search(modules, toggles, query, status, machine, found ? found.standalone : false)
  console.assert(result.needle === "" || result.modules.length === modules.length, "current: the scores are another list's", result.needle)
  return result
}

// the entries that match, best first; equal scores keep their order
function ranked(list, score) {
  var best = list.map(function (item, i) { return { item: item, i: i, score: score(item) } })
    .filter(function (e) { return e.score >= 0 })
    .sort(function (a, b) { return b.score - a.score || a.i - b.i })
    .map(function (e) { return e.item })
  console.assert(best.length <= list.length, "ranked: an entry is listed twice", best.length)
  console.assert(best.indexOf(undefined) < 0, "ranked: an empty entry is ranked", best.length)
  return best
}

function appearanceOption(option) { return option.group === appearanceGroup }

// every module's appearance options as [module index, option index] pairs, in module order (modulesOrdered's, when
// the caller has it)
function appearancePairs(modules, order) {
  console.assert(!order || order.length === modules.length, "appearancePairs: the order is another list's", modules.length)
  var out = []
  ;(order || modulesOrdered(modules)).forEach(function (m) {
    (modules[m].options || []).forEach(function (option, o) { if (appearanceOption(option)) out.push([m, o]) })
  })
  console.assert(new Set(out.map(String)).size === out.length, "appearancePairs: an option is listed twice", out.length)
  return out
}

function moduleGroup(module) {
  var i = module.name.indexOf("/")
  console.assert(i !== 0, "moduleGroup: a group without its name", module.name)
  return i < 0 ? "" : module.name.slice(0, i)
}

function sectionLabel(module) {
  console.assert(!!module.name, "sectionLabel: the module has no name", module.label)
  if (module.label && module.label !== module.name) return module.label
  var group = moduleGroup(module)
  console.assert(!group || module.name.length > group.length + 1, "sectionLabel: a module named by its group alone", module.name)
  return group ? module.name.slice(group.length + 1) : module.name
}

// a grouped module with nothing to set but its enable; one outside a group keeps its own section beside MACHINE
function folded(module) {
  var o = module.options || []
  return o.length === 1 && o[0].key === enableKey && moduleGroup(module) !== ""
}

// the modules in section order: outside any group first, then desktop's, then the other groups; a group's folded
// enable-only modules lead it
function modulesOrdered(modules) {
  console.assert(new Set(modules.map(function (m) { return m.name })).size === modules.length,
    "modulesOrdered: two modules share a name", modules.length)
  var key = function (m) {
    var g = moduleGroup(m)
    return (g === "" ? "0" : g === groupFirst ? "1" : "2" + g) + "/" + (folded(m) ? "0" : "1") + m.name
  }
  var keys = modules.map(key)
  return modules.map(function (m, i) { return i }).sort(function (a, b) { return keys[a] < keys[b] ? -1 : keys[a] > keys[b] ? 1 : 0 })
}

// a section without an entry, or without a hit for the search, drops, and a group header with none left; members: the
// modules or ids whose pending changes mark it; found: search()'s result, else scored here
function sections(modules, toggles, query, status, machine, found) {
  found = current(found, modules, toggles, query, status, machine)
  var needle = found.needle
  console.assert(!needle || found.modules.length === modules.length, "sections: the scores are another list's", needle)
  var entry = function (r) { return r.kind !== "header" }
  var hitCount = function (scores) { return scores.filter(function (s) { return s >= 0 }).length }
  var out = []
  var group = ""
  var add = function (id, label, count, g, members) {
    if (count === 0) return
    if (g !== group) { out.push({ kind: "header", id: "#" + g, label: g }); group = g }
    out.push({ kind: "section", id: id, label: label, count: count, members: members || [id] })
  }
  if (machine) add(machineId, machineTitle(machine), needle ? hitCount(found.machine) : (machine.options || []).length, "")
  add(togglesId, togglesLabel, togglesJoined(found.open, needle ? found.toggles : toggleEntries(toggles, "")).filter(entry).length, "")
  var order = modulesOrdered(modules)
  var appearance = appearancePairs(modules, order).filter(function (p) { return !needle || found.modules[p[0]][p[1]] >= 0 })
  add(appearanceId, appearanceLabel, appearance.length, "",
    appearance.map(function (p) { return optionId(modules[p[0]], modules[p[0]].options[p[1]]) }))
  if (status) add(systemId, systemLabel, (needle ? found.system : systemEntries(status, "")).filter(entry).length, "")
  var count = function (i) {
    return (modules[i].options || []).filter(function (option, o) {
      return !appearanceOption(option) && (!needle || found.modules[i][o] >= 0)
    }).length
  }
  var folds = {}
  order.forEach(function (i) {
    if (!folded(modules[i])) return
    let g = moduleGroup(modules[i])
    folds[g] = folds[g] || { count: 0, members: [] }
    folds[g].count += count(i)
    folds[g].members.push(modules[i].name)
  })
  for (let o = 0; o < order.length; o++) {
    let module = modules[order[o]]
    let g = moduleGroup(module)
    if (!folded(module)) add(module.name, sectionLabel(module), count(order[o]), g)
    else if (folds[g].members[0] === module.name) add(modulesId + g, modulesLabel, folds[g].count, g, folds[g].members)
  }
  console.assert(new Set(out.map(function (r) { return r.id })).size === out.length, "sections: two sections share an id", out.length)
  console.assert(out.length === 0 || out[out.length - 1].kind === "section", "sections: a header with nothing under it", out.length)
  console.assert(out.every(function (r) { return r.kind === "header" || r.members.length > 0 }),
    "sections: a section whose pending changes never mark it", out.length)
  return out
}

// title: what the row shows instead of the option's label; doc: its caption instead of the option's doc
function optionRow(module, option, title, doc) {
  console.assert(!!option, "optionRow: no option for the row", module.name)
  var row = { kind: "option", id: optionId(module, option), option: option }
  if (title) row.title = title
  if (doc) row.doc = doc
  return row
}

// a folded module's enable, titled and captioned by its module
function enableRow(module) {
  console.assert(folded(module), "enableRow: a module with more to set than its enable", module.name)
  return optionRow(module, module.options[0], sectionLabel(module), module.doc || "")
}

// an option's rows: the monitors editor adds one header and its fields for each connected output
function optionRows(module, option) {
  var row = optionRow(module, option)
  if (option.type !== "display") return [row]
  console.assert(option.outputs.length > 0, "optionRows: the editor has no output to show", row.id)
  var out = [row]
  option.outputs.forEach(function (output) {
    out.push({ kind: "header", id: "#" + row.id + "/" + output.name, text: output.name,
      suffix: output.description + (output.disabled ? " :: off" : "") })
    monitorFields(row.id, option, output).forEach(function (field) {
      out.push({ kind: "option", id: row.id + "/" + output.name + "." + field.key, option: field })
    })
  })
  console.assert(new Set(out.map(function (r) { return r.id })).size === out.length, "optionRows: two outputs share a name", out.length)
  console.assert(out.length > option.outputs.length + 1, "optionRows: an output without its fields", out.length)
  return out
}

function monitorFields(parentId, parent, output) {
  console.assert(parent.type === "display", "monitorFields: fields of an option that edits no outputs", parent.type)
  console.assert(output.modes.length > 0, "monitorFields: no mode to pick", output.name)
  console.assert(parentId.charAt(0) !== ":", "monitorFields: no option of dot holds them", parentId)
  var base = { apply: parent.apply, scope: parent.scope, source: "default", doc: "", parentId: parentId, parent: parent, output: output }
  var vrrLabels = {}
  monitorVrr.forEach(function (name, i) { vrrLabels[String(i)] = name })
  var editors = [
    Object.assign({ key: "mode", label: "Mode", type: "enum", nuType: "string", choices: output.modes }, base),
    Object.assign({ key: "scale", label: "Scale", type: "enum", nuType: "float", choices: monitorScales, choice_labels: monitorScaleLabels }, base),
    Object.assign({ key: "position", label: "Position", type: "string", nuType: "string", pattern: monitorPositionPattern }, base),
    Object.assign({ key: "vrr", label: "Variable refresh rate", type: "enum", nuType: "int", choices: [0, 1, 2, 3], choice_labels: vrrLabels }, base)
  ]
  console.assert(editors[editors.length - 1].choices.length === monitorVrr.length, "monitorFields: a vrr mode is not offered", monitorVrr.length)
  console.assert(editors.every(function (field) { return field.parentId === parentId }),
    "monitorFields: a field that would be set on its own", parentId)
  return editors
}

// what an output is saved as, toggle-monitor-scale.nu's monitor-key: on a notebook an external one by its description
var internalPanel = /^(eDP|LVDS|DSI)-/
function outputKey(field) {
  console.assert(!!field.output, "outputKey: a field of no output", field.key)
  console.assert(Array.isArray(field.parent.outputs), "outputKey: the editor lists no outputs", field.parentId)
  var output = field.output
  var outputs = field.parent.outputs
  var travels = !internalPanel.test(output.name) && outputs.some(function (o) { return internalPanel.test(o.name) })
  var same = outputs.filter(function (o) { return o.description === output.description }).length
  return travels && /^[^"\\\n]+$/.test(output.description) && same === 1 ? "desc:" + output.description : output.name
}

// a monitors field's value in a monitors list: the saved entry's, else the output as it runs, vrr the module's own
function monitorField(monitors, field) {
  console.assert(!!field.parentId, "monitorField: no field of an output", field.key)
  console.assert(!!field.output, "monitorField: a field of no output", field.key)
  var key = outputKey(field)
  var entry = (monitors || []).find(function (e) { return e && e.output === key })
  var value = entry ? entry[field.key] : undefined
  if (value === undefined || value === null) value = field.key === "vrr" ? field.parent.vrrDefault : field.output[field.key]
  console.assert(value !== undefined, "monitorField: the output does not say how it runs", field.key)
  if (field.key === "mode") return modeNormalize(value)
  if (field.key !== "scale") return value
  var near = monitorScales.find(function (s) { return Math.abs(s - Number(value)) < monitorScaleTolerance })
  return near !== undefined ? near : Number(value)
}

// the monitors list with a field changed; an output not in it yet joins as it runs, the list sorted by output
function monitorsWith(monitors, field, value) {
  console.assert(["mode", "scale", "position", "vrr"].indexOf(field.key) >= 0, "monitorsWith: no field of an output", field.key)
  console.assert(value !== undefined, "monitorsWith: the field would vanish from the file", field.key)
  console.assert(!!field.output, "monitorsWith: a field of no output", field.key)
  var list = (monitors || []).slice()
  var key = outputKey(field)
  var at = list.findIndex(function (e) { return e && e.output === key })
  var output = field.output
  var entry = at >= 0 ? Object.assign({}, list[at])
    : { output: key, mode: output.mode, position: output.position, scale: output.scale }
  entry[field.key] = value
  if (at >= 0) {
    list[at] = entry
    return list
  }
  return list.concat([entry]).sort(function (a, b) { return String(a.output).localeCompare(String(b.output)) })
}

function toggleIsSwitch(toggle) { return (toggle.states || []).length === 2 && toggle.states[0] === "off" && toggle.states[1] === "on" }

function toggleRow(toggle) {
  console.assert(!!toggle.name, "toggleRow: the toggle has no name", toggle.label)
  console.assert(!toggleStateful(toggle), "toggleRow: a choice of states shown as a switch", toggle.name)
  return { kind: "toggle", id: togglesId + "." + toggle.name, toggle: toggle }
}

function toggleOptionRow(toggle, option) {
  console.assert(!!option.key, "toggleOptionRow: the option has no key", toggle.name)
  console.assert(option.nuType === undefined, "toggleOptionRow: normalized twice, which loses nu's own type", option.key)
  return {
    kind: "option",
    id: togglesId + "." + toggle.name + "." + option.key,
    option: Object.assign({ apply: "live", source: "toggle", toggle: toggle.name }, option, { nuType: option.type, type: typeOf(option) })
  }
}

// a toggle of more states than off and on is a choice of them: segmented or a picker, set through its `set <state>`,
// Left and Right stepping either way; its row keeps the toggle's id
function toggleStateRow(toggle) {
  console.assert(toggleStateful(toggle), "toggleStateRow: a switch shown as a choice", toggle.name)
  var row = toggleOptionRow(toggle, {
    key: "state", label: toggleLabel(toggle), type: "string", choices: toggle.states, value: toggle.state,
    set: "set", stepped: true, doc: ""
  })
  row.id = togglesId + "." + toggle.name
  console.assert(row.option.type === "enum", "toggleStateRow: the states are no choice", toggle.name)
  return row
}

function toggleStateful(toggle) { return (toggle.states || []).length >= 2 && !toggleIsSwitch(toggle) }

function toggleLabel(toggle) {
  console.assert(!!toggle.name, "toggleLabel: the toggle has no name", toggle.label)
  return String(toggle.label || toggle.name)
}

// the toggles as blocks: the plain ones, then each with options or a broken options verb under its own header; every
// row and block scored, 0 without a needle
function toggleBlocks(toggles, needle, level) {
  var plain = []
  var blocks = []
  var header = function (toggle) { return { kind: "header", id: "#" + togglesId + "/" + toggle.name, text: toggleLabel(toggle) } }
  // by what the row shows, not the script name: "Hear OBS output" files as obs-listen; case-folded code points, never
  // localeCompare, whose order follows the process locale (C.UTF-8 files every capital before "route")
  var sorted = toggles.slice().sort(function (a, b) {
    var x = toggleLabel(a).toLowerCase()
    var y = toggleLabel(b).toLowerCase()
    return x < y ? -1 : x > y ? 1 : 0
  })
  for (let t = 0; t < sorted.length; t++) {
    let toggle = sorted[t]
    if (!toggle.available) continue
    let score = needle ? toggleScore(needle, toggle, level) : 0
    // a broken options verb reads as its error under the toggle's header, never as a toggle with no options
    if (toggle.options_error) {
      if (score < 0) continue
      blocks.push({ header: header(toggle), score: score, rows: [{ kind: "check", id: togglesId + "." + toggle.name + ".options",
        level: "FAIL", name: "options", text: String(toggle.options_error), score: score }] })
      continue
    }
    if ((toggle.options || []).length === 0) {
      if (score < 0) continue
      let row = toggleStateful(toggle) ? toggleStateRow(toggle) : toggleRow(toggle)
      row.score = score
      plain.push(row)
      continue
    }
    let rows = toggle.options.map(function (o) {
      return Object.assign(toggleOptionRow(toggle, o), { score: needle ? toggleOptionScore(needle, toggle, o, level) : 0 })
    }).filter(function (r) { return r.score >= 0 })
    if (rows.length > 0) blocks.push({ header: header(toggle), rows: rows, score: Math.max.apply(null, rows.map(function (r) { return r.score })) })
  }
  var lead = plain.length > 0 ? [{ header: null, rows: plain, score: Math.max.apply(null, plain.map(function (r) { return r.score })) }] : []
  var all = lead.concat(blocks)
  console.assert(all.every(function (b) { return b.rows.length > 0 }), "toggleBlocks: a header with nothing under it", all.length)
  console.assert(all.every(function (b) { return b.score >= 0 }), "toggleBlocks: a block that does not fit is listed", all.length)
  return all
}

function blocksFlat(blocks) {
  console.assert(blocks.every(function (b, i) { return b.header !== null || i === 0 }),
    "blocksFlat: a block without a header reads as part of the one above", blocks.length)
  var flat = blocks.reduce(function (out, b) { return out.concat(b.header ? [b.header] : [], b.rows) }, [])
  console.assert(flat.length >= blocks.length, "blocksFlat: a block without a row", flat.length)
  return flat
}

function toggleEntries(toggles, needle, level) { return blocksFlat(toggleBlocks(toggles, needle, level)) }

// dot status --json as rows: the actions, each managed file edited since its apply, then the checks, failing first
function systemEntries(status, needle, level) {
  if (!status) return needle ? [] : [{ kind: "header", id: "#" + systemId + "/loading", text: "status loading" }]
  var checks = (status.checks || []).map(function (c) {
    // --json counts pending work as FAIL for the exit code; the window names it as dot status does
    var level = c.pending ? "todo" : String(c.level)
    return { kind: "check", id: systemId + ".check." + c.check, level: level, name: c.check, text: c.text }
  })
  var pendingRow = function (kind, key, name, text) {
    return { kind: "check", id: systemId + "." + kind + "." + key, level: "pending", name: name, text: text }
  }
  var pending = (status.migrations_pending || []).map(function (m) { return pendingRow("migration", m, "migration", m) })
    .concat((status.system_pending || []).map(function (p) { return pendingRow("system", p, "system", p) }))
    .concat((status.pending_apply || []).map(function (d) { return pendingRow("pending", d.target, d.module, d.target + " :: " + d.drift) }))
  var actions = systemActions.map(function (a) { return Object.assign({ kind: "action", id: systemId + ".action." + a.name }, a) })
  var drifted = status.drift || []
  var drift = drifted.map(function (d) {
    return { kind: "drift", id: systemId + ".drift." + d.target, module: d.module, target: d.target, drift: d.drift }
  })
  var scored = function (r) {
    r.score = needle ? matchScore(needle, fields([r.name, r.module, r.level], [systemLabel], [r.text, r.detail, r.target]), level) : 0
    return r.score >= 0
  }
  var out = []
  // dot status's own order: failing, then pending work, then notes, then passing
  var rank = function (c) { return c.level === "FAIL" ? 0 : c.level === "todo" ? 1 : c.level === "ok" ? 3 : 2 }
  checks.sort(function (a, b) { return rank(a) - rank(b) })
  var generation = { kind: "check", id: systemId + ".generation", level: "info", name: "generation",
    text: String(status.generation || "").replace(/^Generation:\s*/, "") }
  var groups = [["actions", actions], ["edited since apply", drift], ["status", [generation].concat(pending, checks)]]
  for (let g = 0; g < groups.length; g++) {
    let found = groups[g][1].filter(scored)
    if (found.length === 0) continue
    out.push({ kind: "header", id: "#" + systemId + "/" + groups[g][0], text: groups[g][0] })
    out = out.concat(found)
  }
  var entries = out
  console.assert(entries.length === 0 || entries[0].kind === "header", "systemEntries: the first rows lack their header", entries.length)
  console.assert(entries.length === 0 || entries[entries.length - 1].kind !== "header",
    "systemEntries: a header with nothing under it", entries.length)
  return entries
}

// an adopt is followed by an apply, which records the file as the module's output again
function systemCommand(dot, row, choice) {
  console.assert(row.kind === "action" || row.kind === "drift", "systemCommand: a row that runs nothing", row.kind)
  console.assert(row.kind !== "drift" || driftChoices.indexOf(choice) >= 0, "systemCommand: no such choice", choice)
  console.assert(row.kind !== "drift" || row.target.charAt(0) !== "-", "systemCommand: the file's name reads as a flag", row.target)
  if (row.kind === "action") return [dot].concat(row.args)
  if (row.kind === "drift" && choice === "reset") return [dot, "module", "reset", row.target]
  if (row.kind === "drift") {
    return ["sh", "-c", '"$0" module adopt "$1" || exit; "$0" apply "$2"; r=$?; [ $r -eq 3 ] && exit 0; exit $r', dot, row.target, row.module]
  }
  return []
}

// a terminal that stays until a key, so the run's last lines and any prompt stay readable
function terminalCommand(argv, label) {
  console.assert(argv.length > 0, "terminalCommand: a terminal for nothing", label)
  console.assert(label !== "", "terminalCommand: the last line would not say what finished", argv[0])
  return ["app2unit", "-T", "--", "bash", "-c", argv.map(quote).join(" ") + "; echo; read -rsn1 -p " + quote(label + " finished, any key closes")]
}

// a module's options under its group headers, the groups in the order their first option comes; options without a
// group of their own fall in the module's, which its section title already names
function moduleRows(module) {
  var out = []
  var groups = []
  var byGroup = ({})
  for (let o = 0; o < (module.options || []).length; o++) {
    let option = module.options[o]
    if (appearanceOption(option)) continue
    let group = option.group && option.group !== module.name ? option.group : ""
    if (!(group in byGroup)) { byGroup[group] = []; groups.push(group) }
    byGroup[group].push(option)
  }
  for (let g = 0; g < groups.length; g++) {
    if (groups[g]) out.push({ kind: "header", id: "#" + module.name + "/" + groups[g], text: groups[g] })
    for (let o = 0; o < byGroup[groups[g]].length; o++) out = out.concat(optionRows(module, byGroup[groups[g]][o]))
  }
  console.assert(new Set(out.map(function (r) { return r.id })).size === out.length, "moduleRows: two options share a key", module.name)
  console.assert(out.length === 0 || out[out.length - 1].kind !== "header", "moduleRows: a header with nothing under it", module.name)
  return out
}

// the appearance options under a header per module, which names it
function appearanceRows(modules) {
  var out = []
  appearancePairs(modules).forEach(function (p, i, pairs) {
    var module = modules[p[0]]
    if (i === 0 || pairs[i - 1][0] !== p[0]) out.push({ kind: "header", id: "#" + appearanceId + "/" + module.name, text: moduleLabel(module) })
    out = out.concat(optionRows(module, module.options[p[1]]))
  })
  console.assert(out.length === 0 || out[0].kind === "header", "appearanceRows: the first options lack their module's name", out.length)
  console.assert(out.every(function (r) { return r.kind !== "option" || r.option.parentId || appearanceOption(r.option) }),
    "appearanceRows: an option of another group", out.length)
  return out
}

// a search's hits as blocks under their headers, ranked by their best hit, so toggles, the system rows and every
// module's options share one order: Enter or a change right after typing acts on the closest hit
function searchRows(modules, machine, found) {
  console.assert(found.needle !== "", "searchRows: the rows of no search")
  console.assert(found.modules.length === modules.length, "searchRows: the scores are another list's", modules.length)
  var blocks = []
  var best = function (rows) { return Math.max.apply(null, rows.map(function (r) { return r.score })) }
  var push = function (header, rows, score) { if (rows.length > 0) blocks.push({ rows: (header ? [header] : []).concat(rows), score: score }) }
  push(launchHeader(), found.open, found.open.length > 0 ? best(found.open) : -1)
  found.toggleBlocks.forEach(function (b) {
    var rows = ranked(b.rows, function (r) { return r.score })
    push(b.header || { kind: "header", id: "#" + togglesId, text: togglesLabel }, rows, b.score)
  })
  var system = found.system.filter(function (r) { return r.kind !== "header" })
  if (system.length > 0) push(null, found.system, best(system))
  var labelled = (machine ? [machineLabelled(machine)] : []).concat(modules)
  var scores = (machine ? [found.labelled] : []).concat(found.modules)
  var folds = {}
  var foldOrder = []
  console.assert(scores.length === labelled.length, "searchRows: a module without its scores", scores.length)
  labelled.forEach(function (module, m) {
    console.assert(scores[m].length === (module.options || []).length, "searchRows: an option without its score", module.name)
    var scored = ranked((module.options || []).map(function (o, i) { return { option: o, score: scores[m][i] } }),
      function (e) { return e.score })
    if (scored.length === 0) return
    if (m >= (machine ? 1 : 0) && folded(module)) {
      let g = moduleGroup(module)
      if (!(g in folds)) { folds[g] = []; foldOrder.push(g) }
      folds[g].push(Object.assign(enableRow(module), { score: scored[0].score }))
      return
    }
    // each hit sits under its module's header, which names it: a shared label ("Enabled") needs no prefix
    var rows = scored.reduce(function (out, e) { return out.concat(optionRows(module, e.option)) }, [])
    push({ kind: "header", id: "#" + module.name, text: moduleLabel(module) }, rows, scored[0].score)
  })
  foldOrder.forEach(function (g) {
    var rows = ranked(folds[g], function (r) { return r.score })
    push({ kind: "header", id: "#" + modulesId + g, text: (g ? g + " :: " : "") + modulesLabel }, rows, rows[0].score)
  })
  console.assert(blocks.every(function (b) { return b.score >= 0 }), "searchRows: a block that does not fit is listed", blocks.length)
  console.assert(foldOrder.length === Object.keys(folds).length, "searchRows: a folded group is lost", foldOrder.length)
  return ranked(blocks, function (b) { return b.score }).reduce(function (out, b) { return out.concat(b.rows) }, [])
}

// found: as in sections()
function rows(modules, toggles, sectionId, query, status, machine, found) {
  console.assert(typeof sectionId === "string", "rows: no section's id", typeof sectionId)
  console.assert(Array.isArray(toggles), "rows: the toggles are no list", typeof toggles)
  found = current(found, modules, toggles, query, status, machine)
  if (found.needle) return searchRows(modules, machine, found)
  if (sectionId === machineId) return machine ? moduleRows(machine) : []
  if (sectionId === togglesId) return togglesJoined(found.open, toggleEntries(toggles, ""))
  if (sectionId === systemId) return systemEntries(status, "")
  if (sectionId === appearanceId) return appearanceRows(modules)
  if (sectionId.indexOf(modulesId) === 0) {
    let g = sectionId.slice(modulesId.length)
    return modulesOrdered(modules).map(function (i) { return modules[i] })
      .filter(function (m) { return folded(m) && moduleGroup(m) === g }).map(enableRow)
  }
  var module = modules.find(function (m) { return m.name === sectionId })
  return module ? moduleRows(module) : []
}

function selectable(list, index, direction) {
  console.assert(Math.abs(direction) === 1, "selectable: a step that skips rows or never ends", direction)
  console.assert(Number.isInteger(index), "selectable: the index is no integer", index)
  for (let i = index; i >= 0 && i < list.length; i += direction)
    if (list[i].kind !== "header") return i
  return -1
}

function decimals(option) {
  var size = step(option)
  var places = size >= 1 ? 0 : Math.min(6, Math.ceil(-Math.log10(size) - 1e-9))
  console.assert(places >= 0, "decimals: a negative count of decimals", places)
  console.assert(places <= 6, "decimals: more decimals than the field shows", places)
  return places
}

function snap(option, n) {
  console.assert(!isNaN(n), "snap: no number to store", option.key)
  console.assert(!bounded(option.min) || !bounded(option.max) || Number(option.min) <= Number(option.max),
    "snap: the bounds exclude every value", option.key)
  if (bounded(option.min)) n = Math.max(Number(option.min), n)
  if (bounded(option.max)) n = Math.min(Number(option.max), n)
  var snapped = option.type === "int" ? Math.round(n) : Number(n.toFixed(decimals(option)))
  console.assert(isFinite(snapped), "snap: a number dot set would read as null", option.key)
  return snapped
}

function step(option) {
  var size = Number(option.step) || (option.type === "int" ? 1 : 0.01)
  console.assert(size > 0, "step: a step that goes nowhere or back", option.key)
  return size
}

function bounded(value) { return value !== undefined && value !== null }

function sliderable(option) {
  console.assert(!bounded(option.min) || !bounded(option.max) || Number(option.min) < Number(option.max),
    "sliderable: a slider without a way", option.key)
  return (option.type === "int" || option.type === "float") && bounded(option.min) && bounded(option.max)
}

function adjusted(option, value, direction) {
  console.assert(Math.abs(direction) === 1, "adjusted: more than one step", direction)
  console.assert(!option.parentId || value !== undefined, "adjusted: an output's field without its value", option.key)
  if (option.type === "bool") return direction > 0
  if (option.type === "int" || option.type === "float") return snap(option, Number(value) + direction * step(option))
  if (option.type === "enum") {
    let choices = option.choices || []
    if (choices.length === 0) return undefined
    let at = choices.indexOf(value)
    // a value off the list steps onto its first or last choice
    if (at < 0) return choices[direction > 0 ? 0 : choices.length - 1]
    return choices[(at + direction + choices.length) % choices.length]
  }
  return undefined
}

function filesizeText(bytes) {
  var n = Number(bytes)
  console.assert(Number.isInteger(n), "filesizeText: a size in parts of a byte", bytes)
  console.assert(n >= 0, "filesizeText: a negative size", bytes)
  for (let i = 0; i < filesizeShown.length; i++)
    if (n >= filesizeShown[i][1] && n % filesizeShown[i][1] === 0) return n / filesizeShown[i][1] + filesizeShown[i][0]
  return n + "B"
}

function filesizeParse(text) {
  console.assert(typeof text === "string", "filesizeParse: the size is no text", typeof text)
  var m = String(text).trim().toLowerCase().match(/^(\d+(?:\.\d+)?)\s*([kmgt]i?b|b)?$/)
  console.assert(!m || filesizeUnits[m[2] || ""] > 0, "filesizeParse: a unit without its size", m && m[2])
  return m ? Math.round(Number(m[1]) * filesizeUnits[m[2] || ""]) : undefined
}

function toText(option, value) {
  console.assert(!!option.type, "toText: the option was not normalized", option.key)
  console.assert(option.type !== "display" || !value || value.length !== undefined, "toText: the monitors are no list", typeof value)
  if (value === undefined || value === null) return ""
  if (option.type === "int" || option.type === "float") return Number(value).toFixed(decimals(option))
  if (option.type === "filesize") return filesizeText(value)
  if (option.type === "list") return ""
  if (option.type === "display") return (value || []).map(function (e) { return e.output }).join(" ")
  if (option.type === "json") return JSON.stringify(value)
  return String(value)
}

// the default as the caption names it; none for what has no default of its own to go back to
function defaultText(option) {
  console.assert(!!option.type, "defaultText: the option was not normalized", option.key)
  if (!("default" in option) || option.type === "fixed" || option.toggle || option.parentId) return ""
  var value = option.default
  if (value === null || value === undefined) return "unset"
  if (option.type === "bool") return value ? "on" : "off"
  if (option.type === "enum") return choiceLabel(option, value)
  if (Array.isArray(value)) return value.length === 0 ? "none" : value.map(function (c) { return choiceLabel(option, c) }).join(" ")
  var text = toText(option, value)
  return text === "" ? '""' : text
}

// the cursor row's caption: its doc, then its default
function caption(option, doc) {
  var shown = defaultText(option)
  var line = [doc || option.doc || "", shown ? "default " + shown : ""].filter(function (t) { return t !== "" }).join(" :: ")
  console.assert(line.indexOf("undefined") < 0, "caption: a part of the caption is missing", option.key)
  return line
}

// a pattern nu's regex takes and JS does not (an inline flag) is left to dot set to check
function patternFits(option, text) {
  console.assert(typeof text === "string", "patternFits: no text to check", typeof text)
  if (!option.pattern) return true
  try { return new RegExp(option.pattern).test(text) } catch (e) { return true }
}

function fromText(option, text) {
  console.assert(typeof text === "string", "fromText: no text to read", typeof text)
  console.assert(["list", "display", "fixed", "bool"].indexOf(option.type) < 0, "fromText: a type that is not typed in", option.type)
  if (/\?$/.test(option.nuType || "") && String(text).trim() === "") return null
  if (option.type === "int" || option.type === "float") {
    let n = Number(String(text).trim())
    return String(text).trim() === "" || !isFinite(n) ? undefined : snap(option, n)
  }
  if (option.type === "filesize") return filesizeParse(text)
  if (option.type === "json") {
    try { return JSON.parse(text) } catch (e) { return undefined }
  }
  return patternFits(option, String(text)) ? String(text) : undefined
}

// a list option's new entry from its text by element type (a number for list<int|float>), undefined when invalid
function listEntry(option, text) {
  console.assert(/^list</.test(option.nuType), "listEntry: the option is no list", option.nuType)
  console.assert(typeof text === "string", "listEntry: no text to read", typeof text)
  var entry = String(text).trim()
  var element = (String(option.nuType || "").match(/^list<(\w+)>/) || [])[1]
  if (element !== "int" && element !== "float") return entry === "" ? undefined : entry
  var n = Number(entry)
  return entry === "" || !isFinite(n) || (element === "int" && !Number.isInteger(n)) ? undefined : n
}

function encode(option, value) {
  console.assert(typeof value !== "number" || isFinite(value), "encode: a number dot set would read as null", option.key)
  console.assert(option.type !== "filesize" || !value || Number(value) >= 0, "encode: a negative size", value)
  console.assert(typeof value !== "function", "encode: a function is no value", option.key)
  // a cleared nullable option unsets; Number(null) would store 0b
  if (value === undefined || value === null) return "null"
  if (option.type === "filesize") return Number(value) + "b"
  return JSON.stringify(value)
}

function toggleArgument(option, value) {
  console.assert(!!option.toggle, "toggleArgument: no option of a toggle", option.key)
  console.assert(typeof value !== "number" || isFinite(value), "toggleArgument: no number to pass", option.key)
  if (option.type === "list" || option.type === "json") return JSON.stringify(value === undefined ? null : value)
  if (option.type === "bool") return value ? "true" : "false"
  return String(value)
}

// a multi's value with choice switched (own order, new last), a sequence's with it appended, an enum's the choice
function choicePicked(option, value, choice) {
  console.assert(choice !== undefined, "choicePicked: nothing was picked", option.key)
  console.assert(option.type === "sequence" || option.type === "multi" || option.type === "enum",
    "choicePicked: an option without choices", option.type)
  console.assert(option.type === "enum" || !value || Array.isArray(value), "choicePicked: the picks are no list", typeof value)
  if (option.type === "sequence") return (value || []).concat([choice])
  if (option.type !== "multi") return choice
  var list = (value || []).slice()
  var at = list.indexOf(choice)
  if (at >= 0 && option.nonempty && list.length === 1) return list
  if (at >= 0) list.splice(at, 1)
  else list.push(choice)
  // the saved order first, then the choices': switching one off and on again gives the saved value back, not pending
  console.assert(Math.abs(list.length - (value || []).length) === 1, "choicePicked: not exactly one choice was switched", list.length)
  console.assert(!option.nonempty || list.length > 0, "choicePicked: the last choice of a list that needs one went", option.key)
  var saved = option.value || []
  var choices = option.choices || []
  function rank(c) { var i = saved.indexOf(c); return i >= 0 ? i : saved.length + choices.indexOf(c) }
  return list.sort(function (a, b) { return rank(a) - rank(b) })
}

// a choice as the window shows it: its choice_labels name (an extension id's), else the choice itself
function choiceLabel(option, choice) {
  console.assert(choice !== undefined, "choiceLabel: no choice to name", option.key)
  var labels = option.choice_labels || ({})
  if (Object.prototype.hasOwnProperty.call(labels, String(choice))) return String(labels[String(choice)])
  return choice === "" ? "(none)" : String(choice)
}

function choicesMatching(option, filter) {
  console.assert(typeof filter === "string", "choicesMatching: the filter is no text", typeof filter)
  if (filter === "") return option.choices || []
  return ranked(option.choices || [], function (c) { return matchScore(filter, fields([choiceLabel(option, c), c])) })
}

function choicePageStart(cursor) {
  console.assert(Number.isInteger(cursor), "choicePageStart: the cursor is no index", cursor)
  var start = Math.max(0, Math.floor(cursor / choicePageSize) * choicePageSize)
  console.assert(start <= Math.max(0, cursor), "choicePageStart: the cursor is above the page", start)
  console.assert(start + choicePageSize > cursor, "choicePageStart: the cursor is below the page", start)
  return start
}

function strongestApply(options) {
  console.assert(options.every(function (option) { return applyOrder.indexOf(option.apply) >= 0 }),
    "strongestApply: an apply the window does not know", options.length)
  var at = 0
  for (let i = 0; i < options.length; i++) at = Math.max(at, applyOrder.indexOf(options[i].apply))
  return at > 0 ? applyOrder[at] : ""
}
