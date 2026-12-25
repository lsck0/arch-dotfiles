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

function typeOf(option) {
  var type = String(option.type || "").replace(/\?$/, "")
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
  var parsed = String(mode).match(/^(\d+)x(\d+)@(\d+(?:\.\d+)?)(?:Hz)?$/)
  return parsed ? parsed[1] + "x" + parsed[2] + "@" + String(Number(parsed[3])) : String(mode)
}

// one output of hyprctl monitors all -j as the monitors editor reads it
function outputNormalize(output) {
  var modes = monitorModesNamed.slice()
  ;(output.availableModes || []).map(modeNormalize).forEach(function (m) { if (modes.indexOf(m) < 0) modes.push(m) })
  return {
    name: String(output.name), description: String(output.description || ""), disabled: output.disabled === true,
    mode: modeNormalize(output.width + "x" + output.height + "@" + output.refreshRate),
    position: output.x + "x" + output.y, scale: Number(output.scale), modes: modes
  }
}

// outputs: hyprctl's connected outputs, which give the monitors editor its rows and main_monitor its choices
function optionNormalize(option, outputs, vrrDefault) {
  var out = Object.assign({}, option, { nuType: option.type })
  if (outputs.length > 0 && option.editor === "outputs") {
    let names = outputs.map(function (o) { return o.name })
    out.choices = option.value && names.indexOf(option.value) < 0 ? names.concat([option.value]) : names
  }
  if (outputs.length > 0 && option.editor === "monitors") Object.assign(out, { outputs: outputs, vrrDefault: vrrDefault })
  out.type = typeOf(out)
  return out
}

function moduleNormalize(module, outputs) {
  var live = (outputs || []).map(outputNormalize)
  var vrr = (module.options || []).find(function (o) { return o.key === "vrr" })
  var vrrDefault = Math.max(0, vrr ? monitorVrr.indexOf(vrr.value) : 0)
  return Object.assign({}, module, {
    options: (module.options || []).map(function (o) { return optionNormalize(o, live, vrrDefault) })
  })
}

// reset drops the value from the layer that holds it; one held in both drops from the profile, the platform's shows
function resettable(option) {
  if (option.type === "fixed" || option.parentId) return false
  if (option.layers) return option.layers.length > 0
  return option.source === (option.scope === "machine" ? "platform" : "profile")
}

function resetLayer(option) { return option.scope === "machine" || option.source === "platform" ? "platform" : "profile" }

// a user option goes where its value sits, a new one everywhere; store: dot set --json's machine_store
function targetable(option, store) {
  return option.scope === "user" && option.type !== "fixed" && !option.toggle && !option.parentId && !!store && store !== "none"
}

function targetDefault(option) {
  if (option.scope === "machine") return "platform"
  var layers = option.layers || []
  return layers.indexOf("platform") >= 0 && layers.indexOf("profile") < 0 ? "platform" : "profile"
}

// a target other than where the value sits moves it there
function moves(option, target) { return option.scope === "user" && (option.layers || []).length > 0 && option.source !== target }

function quote(argument) { return "'" + String(argument).replace(/'/g, "'\\''") + "'" }

// steps run in turn, each going on past a waiting system part (3), which the chain then ends with
function chained(steps) {
  if (steps.length === 1) return steps[0]
  var step = function (argv) {
    return argv.map(quote).join(" ") + "; r=$?; [ $r -eq 3 ] && s=3; [ $r -eq 0 ] || [ $r -eq 3 ] || exit $r"
  }
  return ["sh", "-c", "s=0; " + steps.map(step).join("; ") + "; exit $s"]
}

function layerFlags(layer) { return layer === "platform" ? ["--machine", "--no-system"] : [] }

// the dot set for a pending entry ({value, option, target, reset}): a user option lands on its target and leaves the
// other layer, so a value set for this machine is not hidden by the profile's, and one set everywhere is not kept twice
function setSteps(dot, id, entry) {
  var option = entry.option
  if (entry.reset) return [[dot, "set", "--default"].concat(layerFlags(resetLayer(option)), ["--", id])]
  var target = option.scope === "machine" ? "platform" : entry.target || targetDefault(option)
  var steps = [[dot, "set"].concat(layerFlags(target), ["--", id, encode(option, entry.value)])]
  if (option.scope !== "user") return steps
  ;(option.layers || []).filter(function (l) { return l !== target }).forEach(function (l) {
    steps.push([dot, "set", "--default"].concat(layerFlags(l), ["--", id]))
  })
  return steps
}

function setCommand(dot, id, entry) { return chained(setSteps(dot, id, entry)) }

function setTouchesMachine(dot, id, entry) {
  return setSteps(dot, id, entry).some(function (argv) { return argv.indexOf("--machine") >= 0 })
}

function notes(text) {
  return String(text || "").split("\n").filter(function (l) { return /(^|: )note: /.test(l) })
    .map(function (l) { return l.slice(l.indexOf("note:") + "note:".length).trim() })
}

function optionId(module, option) { return module.name + "." + option.key }

function equal(a, b) { return JSON.stringify(a) === JSON.stringify(b) }

function moduleLabel(module) { return module.label || module.name }

function segmented(option) { return option.type === "enum" && (option.choices || []).length <= segmentedMax }

// a term's fit in a field of fields(), -1 for none; fuzzy letters stay in one word from its first letter, so "light"
// never fits "playwright"
function termScore(term, field, level) {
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
  return best
}

// fields by kind, each lowercased once (its words split on the first fuzzy look): only names fit as scattered letters,
// which fit nearly any sentence
function fields(names, context, prose, values) {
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
  return out
}

// an option's or toggle's fields by id, built on its first search and kept while that id holds the same object (a
// reload makes new ones): a keystroke scores every option, and building them anew each time cost most of a search;
// a Map, since V4 crashes on a WeakMap held by a library script
const fieldsKept = new Map()

function fieldsOf(id, item, build) {
  var kept = fieldsKept.get(id)
  if (kept && kept.item === item) return kept.list
  var list = build()
  fieldsKept.set(id, { item: item, list: list })
  return list
}

const synonymPhrases = Object.keys(synonyms).map(function (key) { return [new RegExp("(^|\\s)" + key + "(?=\\s|$)"), "$1" + synonyms[key]] })

// a needle's terms: needle, then needle with each synonym phrase in it replaced, whole words only, each split in terms
function termForms(needle) {
  var out = [String(needle).toLowerCase().trim()]
  synonymPhrases.forEach(function (p) {
    out = out.concat(out.filter(function (v) { return p[0].test(v) }).map(function (v) { return v.replace(p[0], p[1]) }))
  })
  return out.map(function (v) { return v.split(/\s+/).filter(function (t) { return t !== "" }) })
}

// summed best weighted scores when every term fits a field (needle or a synonym variant), else -1; needle: a string or
// its termForms(), which a search makes once for every option; level: how loosely, the loosest unless given
function matchScore(needle, list, level) {
  var loosest = level === undefined ? levelFuzzy : level
  var forms = Array.isArray(needle) ? needle : termForms(needle)
  var total = -1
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
  return choices.map(function (c) { return String(c) }).concat(choices.map(function (c) { return choiceLabel(option, c) }))
}

function optionScore(needle, module, option, level) {
  var list = fieldsOf(module.name + "\n" + module.label + "\n" + option.key, option, function () {
    return fields([option.label, option.key, option.group], [module.name, module.label], [option.doc], valueWords(option))
  })
  return matchScore(needle, list, level)
}

// a multi-state toggle's states are searchable ("dark" finds the theme mode), a switch's off and on are not
function toggleScore(needle, toggle, level) {
  var list = fieldsOf(togglesId + "\n" + toggle.name, toggle, function () {
    return fields([toggle.label, toggle.name], [togglesLabel], [], toggleIsSwitch(toggle) ? [] : toggle.states || [])
  })
  return matchScore(needle, list, level)
}

function toggleOptionScore(needle, toggle, option, level) {
  var list = fieldsOf(togglesId + "\n" + toggle.name + "\n" + option.key, option, function () {
    return fields([option.label, option.key], [toggle.name, togglesLabel], [option.doc], valueWords(option))
  })
  return matchScore(needle, list, level)
}

// the launchers that fit, each with its score
function launchEntries(needle, level, standalone) {
  return launchers.filter(function (l) { return !(standalone && l.ipc) }).map(function (l) {
    var score = needle ? matchScore(needle, fields([l.name].concat(l.words), [togglesLabel], [l.detail]), level) : 0
    return Object.assign({ kind: "launch", id: togglesId + ".open." + l.name, score: score }, l)
  }).filter(function (l) { return l.score >= 0 })
}

function launchHeader() { return { kind: "header", id: "#" + togglesId + "/open", text: "open" } }

// QUICK TOGGLES: open rows first; plain toggles get their own header, else they read as part of "open"
function togglesJoined(open, rows) {
  var head = open.length > 0 ? [launchHeader()].concat(open) : []
  if (head.length > 0 && rows.length > 0 && rows[0].kind !== "header")
    rows = [{ kind: "header", id: "#" + togglesId + "/toggles", text: "toggles" }].concat(rows)
  return head.concat(rows)
}

function machineTitle(machine) {
  var host = (machine.options || []).find(function (o) { return o.key === "hostname" })
  var name = host && host.value ? host.value : machine.label && machine.label !== machineId ? machine.label : ""
  return name ? machineLabel + " :: " + name : machineLabel
}

function machineLabelled(machine) { return Object.assign({}, machine, { label: machineTitle(machine) }) }

function hits(list) { return list.some(function (r) { return r.kind !== "header" }) }

// scored once for sections() and rows(); the strictest level that finds anything wins ("dpi": Wine dpi, no
// scattered letters); standalone: the window runs without the shell, kept in the result for current() to score again
function search(modules, toggles, query, status, machine, standalone) {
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
  out.labelled = machine ? scores(machineLabelled(machine), out.level) : []
  return out
}

// A search() result fit for these modules: QML may re-evaluate sections() or rows() on a reloaded module list before
// the found binding catches up, and scores of the old list would index past its end
function current(found, modules, toggles, query, status, machine) {
  var fits = found && (!found.needle || (found.modules || []).length === modules.length)
  return fits ? found : search(modules, toggles, query, status, machine, found ? found.standalone : false)
}

// the entries that match, best first; equal scores keep their order
function ranked(list, score) {
  return list.map(function (item, i) { return { item: item, i: i, score: score(item) } })
    .filter(function (e) { return e.score >= 0 })
    .sort(function (a, b) { return b.score - a.score || a.i - b.i })
    .map(function (e) { return e.item })
}

function appearanceOption(option) { return option.group === appearanceGroup }

// every module's appearance options as [module index, option index] pairs, in module order (modulesOrdered's, when
// the caller has it)
function appearancePairs(modules, order) {
  var out = []
  ;(order || modulesOrdered(modules)).forEach(function (m) {
    (modules[m].options || []).forEach(function (option, o) { if (appearanceOption(option)) out.push([m, o]) })
  })
  return out
}

function moduleGroup(module) { var i = module.name.indexOf("/"); return i < 0 ? "" : module.name.slice(0, i) }

function sectionLabel(module) {
  if (module.label && module.label !== module.name) return module.label
  var group = moduleGroup(module)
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
  return out
}

// title: what the row shows instead of the option's label; doc: its caption instead of the option's doc
function optionRow(module, option, title, doc) {
  var row = { kind: "option", id: optionId(module, option), option: option }
  if (title) row.title = title
  if (doc) row.doc = doc
  return row
}

// a folded module's enable, titled and captioned by its module
function enableRow(module) { return optionRow(module, module.options[0], sectionLabel(module), module.doc || "") }

// an option's rows: the monitors editor adds one header and its fields for each connected output
function optionRows(module, option) {
  var row = optionRow(module, option)
  if (option.type !== "display") return [row]
  var out = [row]
  option.outputs.forEach(function (output) {
    out.push({ kind: "header", id: "#" + row.id + "/" + output.name, text: output.name,
      suffix: output.description + (output.disabled ? " :: off" : "") })
    monitorFields(row.id, option, output).forEach(function (field) {
      out.push({ kind: "option", id: row.id + "/" + output.name + "." + field.key, option: field })
    })
  })
  return out
}

function monitorFields(parentId, parent, output) {
  var base = { apply: parent.apply, scope: parent.scope, source: "default", doc: "", parentId: parentId, parent: parent, output: output }
  var vrrLabels = {}
  monitorVrr.forEach(function (name, i) { vrrLabels[String(i)] = name })
  return [
    Object.assign({ key: "mode", label: "Mode", type: "enum", nuType: "string", choices: output.modes }, base),
    Object.assign({ key: "scale", label: "Scale", type: "enum", nuType: "float", choices: monitorScales, choice_labels: monitorScaleLabels }, base),
    Object.assign({ key: "position", label: "Position", type: "string", nuType: "string", pattern: monitorPositionPattern }, base),
    Object.assign({ key: "vrr", label: "Variable refresh rate", type: "enum", nuType: "int", choices: [0, 1, 2, 3], choice_labels: vrrLabels }, base)
  ]
}

// a monitors field's value in a monitors list: the saved entry's, else the output as it runs, vrr the module's own
function monitorField(monitors, field) {
  var entry = (monitors || []).find(function (e) { return e && e.output === field.output.name })
  var value = entry ? entry[field.key] : undefined
  if (value === undefined || value === null) value = field.key === "vrr" ? field.parent.vrrDefault : field.output[field.key]
  if (field.key === "mode") return modeNormalize(value)
  if (field.key !== "scale") return value
  var near = monitorScales.find(function (s) { return Math.abs(s - Number(value)) < monitorScaleTolerance })
  return near !== undefined ? near : Number(value)
}

// the monitors list with a field changed; an output not in it yet joins as it runs, the list sorted by output
function monitorsWith(monitors, field, value) {
  var list = (monitors || []).slice()
  var at = list.findIndex(function (e) { return e && e.output === field.output.name })
  var output = field.output
  var entry = at >= 0 ? Object.assign({}, list[at])
    : { output: output.name, mode: output.mode, position: output.position, scale: output.scale }
  entry[field.key] = value
  if (at >= 0) {
    list[at] = entry
    return list
  }
  return list.concat([entry]).sort(function (a, b) { return String(a.output).localeCompare(String(b.output)) })
}

function toggleIsSwitch(toggle) { return (toggle.states || []).length === 2 && toggle.states[0] === "off" && toggle.states[1] === "on" }

function toggleRow(toggle) { return { kind: "toggle", id: togglesId + "." + toggle.name, toggle: toggle } }

function toggleOptionRow(toggle, option) {
  return {
    kind: "option",
    id: togglesId + "." + toggle.name + "." + option.key,
    option: Object.assign({ apply: "live", source: "toggle", toggle: toggle.name }, option, { nuType: option.type, type: typeOf(option) })
  }
}

// a toggle of more states than off and on is a choice of them: segmented or a picker, set through its `set <state>`,
// Left and Right stepping either way; its row keeps the toggle's id
function toggleStateRow(toggle) {
  var row = toggleOptionRow(toggle, {
    key: "state", label: toggleLabel(toggle), type: "string", choices: toggle.states, value: toggle.state,
    set: "set", stepped: true, doc: ""
  })
  row.id = togglesId + "." + toggle.name
  return row
}

function toggleStateful(toggle) { return (toggle.states || []).length >= 2 && !toggleIsSwitch(toggle) }

function toggleLabel(toggle) { return String(toggle.label || toggle.name) }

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
  return lead.concat(blocks)
}

function blocksFlat(blocks) {
  return blocks.reduce(function (out, b) { return out.concat(b.header ? [b.header] : [], b.rows) }, [])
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
  return out
}

// an adopt is followed by an apply, which records the file as the module's output again
function systemCommand(dot, row, choice) {
  if (row.kind === "action") return [dot].concat(row.args)
  if (row.kind === "drift" && choice === "reset") return [dot, "module", "reset", row.target]
  if (row.kind === "drift") {
    return ["sh", "-c", '"$0" module adopt "$1" || exit; "$0" apply "$2"; r=$?; [ $r -eq 3 ] && exit 0; exit $r', dot, row.target, row.module]
  }
  return []
}

// a terminal that stays until a key, so the run's last lines and any prompt stay readable
function terminalCommand(argv, label) {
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
  return out
}

// a search's hits as blocks under their headers, ranked by their best hit, so toggles, the system rows and every
// module's options share one order: Enter or a change right after typing acts on the closest hit
function searchRows(modules, machine, found) {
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
  labelled.forEach(function (module, m) {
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
  return ranked(blocks, function (b) { return b.score }).reduce(function (out, b) { return out.concat(b.rows) }, [])
}

// found: as in sections()
function rows(modules, toggles, sectionId, query, status, machine, found) {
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

// a section's caption under its title: a module's doc
function sectionDoc(modules, sectionId) {
  var module = modules.find(function (m) { return m.name === sectionId })
  return module ? String(module.doc || "") : ""
}

function selectable(list, index, direction) {
  for (let i = index; i >= 0 && i < list.length; i += direction)
    if (list[i].kind !== "header") return i
  return -1
}

function decimals(option) {
  var size = step(option)
  return size >= 1 ? 0 : Math.min(6, Math.ceil(-Math.log10(size) - 1e-9))
}

function snap(option, n) {
  if (bounded(option.min)) n = Math.max(Number(option.min), n)
  if (bounded(option.max)) n = Math.min(Number(option.max), n)
  return option.type === "int" ? Math.round(n) : Number(n.toFixed(decimals(option)))
}

function step(option) { return Number(option.step) || (option.type === "int" ? 1 : 0.01) }

function bounded(value) { return value !== undefined && value !== null }

function sliderable(option) {
  return (option.type === "int" || option.type === "float") && bounded(option.min) && bounded(option.max)
}

function adjusted(option, value, direction) {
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
  for (let i = 0; i < filesizeShown.length; i++)
    if (n >= filesizeShown[i][1] && n % filesizeShown[i][1] === 0) return n / filesizeShown[i][1] + filesizeShown[i][0]
  return n + "B"
}

function filesizeParse(text) {
  var m = String(text).trim().toLowerCase().match(/^(\d+(?:\.\d+)?)\s*([kmgt]i?b|b)?$/)
  return m ? Math.round(Number(m[1]) * filesizeUnits[m[2] || ""]) : undefined
}

function toText(option, value) {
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
  return [doc || option.doc || "", shown ? "default " + shown : ""].filter(function (t) { return t !== "" }).join(" :: ")
}

// a pattern nu's regex takes and JS does not (an inline flag) is left to dot set to check
function patternFits(option, text) {
  if (!option.pattern) return true
  try { return new RegExp(option.pattern).test(text) } catch (e) { return true }
}

function fromText(option, text) {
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
  var entry = String(text).trim()
  var element = (String(option.nuType || "").match(/^list<(\w+)>/) || [])[1]
  if (element !== "int" && element !== "float") return entry === "" ? undefined : entry
  var n = Number(entry)
  return entry === "" || !isFinite(n) || (element === "int" && !Number.isInteger(n)) ? undefined : n
}

function encode(option, value) {
  // a cleared nullable option unsets; Number(null) would store 0b
  if (value === undefined || value === null) return "null"
  if (option.type === "filesize") return Number(value) + "b"
  return JSON.stringify(value)
}

function toggleArgument(option, value) {
  if (option.type === "list" || option.type === "json") return JSON.stringify(value === undefined ? null : value)
  if (option.type === "bool") return value ? "true" : "false"
  return String(value)
}

// a multi's value with choice switched (own order, new last), a sequence's with it appended, an enum's the choice
function choicePicked(option, value, choice) {
  if (option.type === "sequence") return (value || []).concat([choice])
  if (option.type !== "multi") return choice
  var list = (value || []).slice()
  var at = list.indexOf(choice)
  if (at >= 0 && option.nonempty && list.length === 1) return list
  if (at >= 0) list.splice(at, 1)
  else list.push(choice)
  // the saved order first, then the choices': switching one off and on again gives the saved value back, not pending
  var saved = option.value || []
  var choices = option.choices || []
  function rank(c) { var i = saved.indexOf(c); return i >= 0 ? i : saved.length + choices.indexOf(c) }
  return list.sort(function (a, b) { return rank(a) - rank(b) })
}

// a choice as the window shows it: its choice_labels name (an extension id's), else the choice itself
function choiceLabel(option, choice) {
  var labels = option.choice_labels || ({})
  if (Object.prototype.hasOwnProperty.call(labels, String(choice))) return String(labels[String(choice)])
  return choice === "" ? "(none)" : String(choice)
}

function choicesMatching(option, filter) {
  if (filter === "") return option.choices || []
  return ranked(option.choices || [], function (c) { return matchScore(filter, fields([choiceLabel(option, c), c])) })
}

function choicePageStart(cursor) { return Math.max(0, Math.floor(cursor / choicePageSize) * choicePageSize) }

function strongestApply(options) {
  var at = 0
  for (let i = 0; i < options.length; i++) at = Math.max(at, applyOrder.indexOf(options[i].apply))
  return at > 0 ? applyOrder[at] : ""
}
