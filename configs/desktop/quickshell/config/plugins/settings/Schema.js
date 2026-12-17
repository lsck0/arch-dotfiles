.pragma library

// the machine's platform file, which dot set --json lists beside the modules and dot set takes as platform.<key>
const machineId = "platform"
const machineLabel = "MACHINE"
const togglesId = ":toggles"
const togglesLabel = "QUICK TOGGLES"
const systemId = ":system"
const systemLabel = "SYSTEM"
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
const filesizeUnits = { "": 1, b: 1, kb: 1e3, mb: 1e6, gb: 1e9, tb: 1e12, kib: 1024, mib: 1048576, gib: 1073741824, tib: 1099511627776 }
// a search phrase also searched as what the options call it: a newcomer's word the labels and docs never use
const synonyms = { "caps lock": "nocaps", "timeout": "idle", "startup": "autostart", "printer": "printing" }
// a field's share of a term's score: labels and keys whole, module less, docs less, enum values and states least
const weights = { name: 1, context: 0.6, prose: 0.5, value: 0.25 }
// scattered letters may skip at most this many per letter after the first, so "dpi" fits no "desktop_quotes_file"
const fuzzyGaps = 3
const filesizeShown = [["TiB", 1099511627776], ["GiB", 1073741824], ["MiB", 1048576], ["KiB", 1024]]

function typeOf(option) {
  var type = String(option.type || "").replace(/\?$/, "")
  if (option.fixed) return "fixed"
  // an ordered list is a sequence: a pick appends, and may repeat (a bar's separators)
  if ((option.choices || []).length > 0) return !/^list</.test(type) ? "enum" : option.ordered ? "sequence" : "multi"
  if (["bool", "int", "float", "path", "string", "filesize"].indexOf(type) >= 0) return type
  if (/^list<(string|path|int|float)>$/.test(type)) return "list"
  return "json"
}

function moduleNormalize(module) {
  return Object.assign({}, module, {
    options: (module.options || []).map(function (o) { return Object.assign({}, o, { nuType: o.type, type: typeOf(o) }) })
  })
}

function resettable(option) {
  return option.type !== "fixed" && option.source === (option.scope === "machine" ? "platform" : "profile")
}

function notes(text) {
  return String(text || "").split("\n").filter(function (l) { return /(^|: )note: /.test(l) })
    .map(function (l) { return l.slice(l.indexOf("note:") + "note:".length).trim() })
}

function optionId(module, option) { return module.name + "." + option.key }

function equal(a, b) { return JSON.stringify(a) === JSON.stringify(b) }

function moduleLabel(module) { return module.label || module.name }

function segmented(option) { return option.type === "enum" && (option.choices || []).length <= segmentedMax }

// a term's fit, -1 for none; fuzzy letters stay in one word from its first letter, so "light" never fits "playwright"
function termScore(term, text, fuzzy) {
  var hay = String(text === undefined || text === null ? "" : text).toLowerCase()
  if (hay === term) return 4000
  var at = hay.indexOf(term)
  if (at >= 0) return 2000 - Math.min(at, 500) + (at === 0 || /[^a-z0-9]/.test(hay[at - 1]) ? 1000 : 0)
  if (!fuzzy) return -1
  var best = -1
  var offset = 0
  var words = hay.split(/([\s\/.]+)/)
  for (let w = 0; w < words.length; offset += words[w].length, w++) {
    let word = words[w]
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

// fields by kind as [text, weight, fuzzy]: only names fuzzily, since scattered letters fit nearly any sentence
function fields(names, context, prose, values) {
  var out = []
  var add = function (list, weight, fuzzy) { (list || []).forEach(function (t) { out.push([t, weight, fuzzy]) }) }
  add(names, weights.name, true)
  add(context, weights.context, false)
  add(prose, weights.prose, false)
  add(values, weights.value, false)
  return out
}

// needle, then needle with each synonym phrase in it replaced, whole words only
function variants(needle) {
  var out = [needle]
  for (let key in synonyms) {
    let phrase = new RegExp("(^|\\s)" + key + "(?=\\s|$)")
    out = out.concat(out.filter(function (v) { return phrase.test(v) }).map(function (v) { return v.replace(phrase, "$1" + synonyms[key]) }))
  }
  return out
}

// summed best weighted scores when every term fits a field (needle or a synonym variant), else -1
function matchScore(needle, list, fuzzy) {
  var forms = variants(String(needle).toLowerCase().trim())
  var total = -1
  for (let v = 0; v < forms.length; v++) {
    let terms = forms[v].split(/\s+/).filter(function (t) { return t !== "" })
    let sum = 0
    for (let t = 0; t < terms.length && sum >= 0; t++) {
      let best = -1
      for (let f = 0; f < list.length; f++) {
        let score = termScore(terms[t], list[f][0], list[f][2] && fuzzy !== false)
        if (score >= 0) best = Math.max(best, score * list[f][1])
      }
      sum = best < 0 ? -1 : sum + best
    }
    total = Math.max(total, sum)
  }
  return total
}

function contains(needle, list, fuzzy) { return matchScore(needle, list, fuzzy) >= 0 }

// an enum's values, as stored and as shown
function valueWords(option) {
  if (option.type !== "enum") return []
  return (option.choices || []).map(function (c) { return String(c) }).concat((option.choices || []).map(function (c) { return choiceLabel(option, c) }))
}

function optionScore(needle, module, option, fuzzy) {
  return matchScore(needle, fields([option.label, option.key, option.group], [module.name, module.label], [option.doc], valueWords(option)), fuzzy)
}

// a multi-state toggle's states are searchable ("dark" finds the theme mode), a switch's off and on are not
function toggleMatches(needle, toggle, fuzzy) {
  var states = toggleIsSwitch(toggle) ? [] : toggle.states || []
  return contains(needle, fields([toggle.label, toggle.name], [togglesLabel], [], states), fuzzy)
}

function toggleOptionMatches(needle, toggle, option, fuzzy) {
  return contains(needle, fields([option.label, option.key], [toggle.name, togglesLabel], [option.doc], valueWords(option)), fuzzy)
}

function launchEntries(needle, fuzzy, standalone) {
  var hits = launchers.filter(function (l) {
    return !(standalone && l.ipc) && (!needle || contains(needle, fields([l.name].concat(l.words), [togglesLabel], [l.detail]), fuzzy))
  }).map(function (l) { return Object.assign({ kind: "launch", id: togglesId + ".open." + l.name }, l) })
  return hits.length > 0 ? [{ kind: "header", id: "#" + togglesId + "/open", text: "open" }].concat(hits) : []
}

// QUICK TOGGLES: open rows first; plain toggles get their own header, else they read as part of "open"
function togglesJoined(open, rows) {
  if (open.length > 0 && rows.length > 0 && rows[0].kind !== "header")
    rows = [{ kind: "header", id: "#" + togglesId + "/toggles", text: "toggles" }].concat(rows)
  return open.concat(rows)
}

function machineLabelled(machine) { return Object.assign({}, machine, { label: machineLabel }) }

// scored once for sections() and rows(); fuzzy letters count only when no word or substring fits ("dpi": Wine dpi)
// standalone: the window runs without the shell, kept in the result for current() to score again with
function search(modules, toggles, query, status, machine, standalone) {
  var needle = query.trim().toLowerCase()
  if (!needle) return { needle: "", fuzzy: true, standalone: standalone, open: launchEntries("", true, standalone) }
  var scores = function (module, fuzzy) {
    return (module.options || []).map(function (o) { return optionScore(needle, module, o, fuzzy) })
  }
  var pass = function (fuzzy) {
    return {
      needle: needle,
      fuzzy: fuzzy,
      standalone: standalone,
      open: launchEntries(needle, fuzzy, standalone),
      toggles: toggleEntries(toggles, needle, fuzzy),
      system: systemEntries(status, needle, fuzzy),
      machine: machine ? scores(machine, fuzzy) : [],
      modules: modules.map(function (m) { return scores(m, fuzzy) })
    }
  }
  var entry = function (r) { return r.kind !== "header" }
  var hit = function (s) { return s >= 0 }
  var strict = pass(false)
  var any = strict.open.some(entry) || strict.toggles.some(entry) || strict.system.some(entry)
    || strict.machine.some(hit) || strict.modules.some(function (s) { return s.some(hit) })
  var out = any ? strict : pass(true)
  out.labelled = machine ? scores(machineLabelled(machine), out.fuzzy) : []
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

function moduleGroup(module) { var i = module.name.indexOf("/"); return i < 0 ? "" : module.name.slice(0, i) }

function sectionLabel(module) {
  if (module.label && module.label !== module.name) return module.label
  var group = moduleGroup(module)
  return group ? module.name.slice(group.length + 1) : module.name
}

// empty sections drop; a search only zeroes counts, so indices hold; found: search()'s result, else scored here
function sections(modules, toggles, query, status, machine, found) {
  found = current(found, modules, toggles, query, status, machine)
  var needle = found.needle
  var entry = function (r) { return r.kind !== "header" }
  var hits = function (scores) { return scores.filter(function (s) { return s >= 0 }).length }
  var section = function (id, label, count) { return { kind: "section", id: id, label: label, count: count } }
  var out = machine ? [section(machineId, machineLabel, needle ? hits(found.machine) : (machine.options || []).length)] : []
  out.push(section(togglesId, togglesLabel,
    togglesJoined(found.open, needle ? found.toggles : toggleEntries(toggles, "", true)).filter(entry).length))
  if (status) out.push(section(systemId, systemLabel, (needle ? found.system : systemEntries(status, "", true)).filter(entry).length))
  // a module outside any group (scripts, skills) comes first, under no header, beside MACHINE and the others
  var group = ""
  var key = function (m) { return (moduleGroup(m) ? "1" : "0") + m.name }
  var order = modules.map(function (m, i) { return i })
    .sort(function (a, b) { return key(modules[a]) < key(modules[b]) ? -1 : key(modules[a]) > key(modules[b]) ? 1 : 0 })
  for (let m = 0; m < order.length; m++) {
    let module = modules[order[m]]
    let options = module.options || []
    if (options.length === 0) continue
    let g = moduleGroup(module)
    if (g !== group) { out.push({ kind: "header", id: "#" + g, label: g }); group = g }
    out.push(section(module.name, sectionLabel(module), needle ? hits(found.modules[order[m]]) : options.length))
  }
  return out
}

// title: what the row shows instead of the option's label, a search's "proxychains Enabled" among several Enabled
function optionRow(module, option, title) {
  var row = { kind: "option", id: optionId(module, option), option: option }
  if (title) row.title = title
  return row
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

function toggleLabel(toggle) { return String(toggle.label || toggle.name) }

function toggleEntries(toggles, needle, fuzzy) {
  var plain = []
  var grouped = []
  // by what the row shows, not the script name: "Hear OBS output" files as obs-listen
  var sorted = toggles.slice().sort(function (a, b) { return toggleLabel(a).localeCompare(toggleLabel(b)) })
  for (let t = 0; t < sorted.length; t++) {
    let toggle = sorted[t]
    if (!toggle.available) continue
    // a broken options verb reads as its error under the toggle's header, never as a toggle with no options
    if (toggle.options_error) {
      if (needle && !toggleMatches(needle, toggle, fuzzy)) continue
      grouped.push({ kind: "header", id: "#" + togglesId + "/" + toggle.name, text: toggleLabel(toggle) })
      grouped.push({ kind: "check", id: togglesId + "." + toggle.name + ".options", level: "FAIL", name: "options", text: String(toggle.options_error) })
      continue
    }
    if ((toggle.options || []).length === 0) {
      if (!needle || toggleMatches(needle, toggle, fuzzy)) plain.push(toggleRow(toggle))
      continue
    }
    let options = toggle.options.filter(function (o) { return !needle || toggleOptionMatches(needle, toggle, o, fuzzy) })
    if (options.length > 0) grouped.push({ kind: "header", id: "#" + togglesId + "/" + toggle.name, text: toggleLabel(toggle) })
    for (let o = 0; o < options.length; o++) grouped.push(toggleOptionRow(toggle, options[o]))
  }
  return plain.concat(grouped)
}

// dot status --json as rows: the actions, each managed file edited since its apply, then the checks, failing first
function systemEntries(status, needle, fuzzy) {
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
  var match = function (r) {
    return !needle || contains(needle, fields([r.name, r.module, r.level], [systemLabel], [r.text, r.detail, r.target]), fuzzy)
  }
  var out = []
  // dot status's own order: failing, then pending work, then notes, then passing
  var rank = function (c) { return c.level === "FAIL" ? 0 : c.level === "todo" ? 1 : c.level === "ok" ? 3 : 2 }
  checks.sort(function (a, b) { return rank(a) - rank(b) })
  var groups = [["actions", actions], ["edited since apply", drift],
    ["status", [{ kind: "check", id: systemId + ".generation", level: "info", name: "generation", text: String(status.generation || "").replace(/^Generation:\s*/, "") }]
      .concat(pending, checks)]]
  for (let g = 0; g < groups.length; g++) {
    let hits = groups[g][1].filter(match)
    if (hits.length === 0) continue
    out.push({ kind: "header", id: "#" + systemId + "/" + groups[g][0], text: groups[g][0] })
    out = out.concat(hits)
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
  var quote = function (a) { return "'" + String(a).replace(/'/g, "'\\''") + "'" }
  return ["app2unit", "-T", "--", "bash", "-c", argv.map(quote).join(" ") + "; echo; read -rsn1 -p " + quote(label + " finished, any key closes")]
}

// a module's options under its group headers, the groups in the order their first option comes
function moduleRows(module) {
  var out = []
  var groups = []
  var byGroup = ({})
  for (let o = 0; o < (module.options || []).length; o++) {
    let option = module.options[o]
    let group = option.group || ""
    if (!(group in byGroup)) { byGroup[group] = []; groups.push(group) }
    byGroup[group].push(option)
  }
  for (let g = 0; g < groups.length; g++) {
    if (groups[g]) out.push({ kind: "header", id: "#" + module.name + "/" + groups[g], text: groups[g] })
    for (let o = 0; o < byGroup[groups[g]].length; o++) out.push(optionRow(module, byGroup[groups[g]][o]))
  }
  return out
}

// found: as in sections()
function rows(modules, toggles, sectionId, query, status, machine, found) {
  found = current(found, modules, toggles, query, status, machine)
  var needle = found.needle
  var out = []
  if (needle) {
    let labelled = (machine ? [machineLabelled(machine)] : []).concat(modules)
    let scores = (machine ? [found.labelled] : []).concat(found.modules)
    let hits = togglesJoined(found.open, found.toggles)
    if (hits.length > 0) out.push({ kind: "header", id: "#" + togglesId, text: togglesLabel })
    out = out.concat(hits)
    out = out.concat(found.system)
    // the module with the best hit first, so Enter or a change right after typing acts on the closest option
    let groups = ranked(labelled.map(function (module, m) {
      let scored = ranked((module.options || []).map(function (o, i) { return { option: o, score: scores[m][i] } }),
        function (e) { return e.score })
      return { module: module, scored: scored }
    }), function (g) { return g.scored.length > 0 ? g.scored[0].score : -1 })
    for (let g = 0; g < groups.length; g++) {
      let module = groups[g].module
      out.push({ kind: "header", id: "#" + module.name, text: moduleLabel(module) })
      // each hit sits under its module's header, which names it: a shared label ("Enabled") needs no prefix
      for (let o = 0; o < groups[g].scored.length; o++) out.push(optionRow(module, groups[g].scored[o].option, ""))
    }
    return out
  }
  if (sectionId === machineId) return machine ? moduleRows(machine) : []
  if (sectionId === togglesId) return togglesJoined(found.open, toggleEntries(toggles, ""))
  if (sectionId === systemId) return systemEntries(status, "")
  var module = modules.find(function (m) { return m.name === sectionId })
  return module ? moduleRows(module) : []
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
  if (option.type === "json") return JSON.stringify(value)
  return String(value)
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
  return String(text)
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
