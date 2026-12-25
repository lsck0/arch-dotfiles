.pragma library

function entryName(entry) {
  console.assert(!entry || typeof entry === "object", "entryName: takes the entry, not its id", entry)
  var name = String((entry && entry.name) || (entry && entry.id) || "")
  console.assert(name !== "" || !entry || !entry.id, "entryName: loses the id")
  return name
}

function entrySubtext(entry) {
  console.assert(!entry || typeof entry === "object", "entrySubtext: takes the entry, not its id", entry)
  var subtext = String((entry && entry.genericName) || "")
  console.assert(subtext !== "" || !entry || !entry.genericName, "entrySubtext: loses the generic name")
  return subtext
}

function keywordText(entry) {
  console.assert(entry !== undefined, "keywordText: no entry")
  console.assert(!entry || typeof entry === "object", "keywordText: takes the entry, not its id", entry)
  try {
    if (entry && entry.keywords && typeof entry.keywords.join === "function") return entry.keywords.join(" ")
  } catch (e) {
  }
  return ""
}

function entrySearchText(entry) {
  console.assert(!entry || typeof entry === "object", "entrySearchText: takes the entry, not its id", entry)
  if (!entry) return ""
  var text = [entry.name, entry.genericName, entry.comment, keywordText(entry), entry.id].join(" ").toLowerCase()
  console.assert(text.length >= 4, "entrySearchText: a field is left out", text)
  return text
}

function wordText(value) {
  var words = String(value || "")
    .replace(/([a-z0-9])([A-Z])/g, "$1 $2")
    .replace(/[._:/\\-]+/g, " ")
    .toLowerCase()
  console.assert(!words.includes("_"), "wordText: joins two words", words)
  console.assert(!words.includes("/"), "wordText: joins two words", words)
  return words
}

function entryAcronym(entry) {
  console.assert(!entry || typeof entry === "object", "entryAcronym: takes the entry, not its id", entry)
  var acronym = wordText([entry && entry.name, entry && entry.genericName, keywordText(entry), entry && entry.id].join(" "))
    .split(/[^a-z0-9]+/).filter(Boolean).map(function(w) { return w.charAt(0) }).join("")
  console.assert(!/[^a-z0-9]/.test(acronym), "entryAcronym: a letter nobody types", acronym)
  return acronym
}

// the lowered texts a query is read against, built once per entry id while index (an object) is kept
function entryKeys(entry, index) {
  console.assert(!index || typeof index === "object", "entryKeys: the index is no map", index)
  var id = String((entry && entry.id) || "")
  var keys = index && id ? index[id] : undefined
  console.assert(!keys || keys.hay !== undefined, "entryKeys: the index holds something else", id)
  if (keys) return keys
  keys = { hay: entrySearchText(entry), acronym: entryAcronym(entry), name: entryName(entry).toLowerCase(), id: id.toLowerCase() }
  if (index && id) index[id] = keys
  return keys
}

function queryTerms(q) {
  console.assert(q === q.trim(), "queryTerms: a query with space around it has an empty term", q)
  var terms = q.split(/\s+/)
  console.assert(terms.length > 0, "queryTerms: no term", q)
  return terms
}

function keysTermMatches(keys, term) {
  console.assert(term !== undefined, "keysTermMatches: no term")
  console.assert(keys.hay !== undefined, "keysTermMatches: takes an entry's keys, not the entry")
  return !term || keys.hay.indexOf(term) >= 0 || (term.length <= 5 && keys.acronym.indexOf(term) >= 0)
}

var TIER_NAME_PREFIX = 6
var TIER_ID_PREFIX = 5
var TIER_NAME_OR_ID = 4
var TIER_HAYSTACK = 3
var TIER_ACRONYM = 2
var TIER_TERMS = 1

// q lowered and trimmed, terms its words. tier: how the query matched, ranked above frecency; score: the finer order
// inside a tier. null when it does not match
function keysMatch(keys, q, terms) {
  console.assert(q !== "", "keysMatch: every name starts with an empty query")
  console.assert(terms.length > 0, "keysMatch: no term", q)
  for (var i = 0; i < terms.length; i++) if (!keysTermMatches(keys, terms[i])) return null

  var name = keys.name
  var id = keys.id
  var haystack = keys.hay
  var directName = name.indexOf(q)
  var directId = id.indexOf(q)
  if (directName === 0) return { tier: TIER_NAME_PREFIX, score: -name.length }
  if (directId === 0) return { tier: TIER_ID_PREFIX, score: -id.length }
  if (directName > 0) return { tier: TIER_NAME_OR_ID, score: -directName * 10 - name.length }
  if (directId > 0) return { tier: TIER_NAME_OR_ID, score: -directId * 10 - id.length }

  var hayIndex = haystack.indexOf(q)
  if (hayIndex >= 0) return { tier: TIER_HAYSTACK, score: -hayIndex }

  var acronym = keys.acronym
  var acronymIndex = acronym.indexOf(q)
  if (acronymIndex >= 0) return { tier: TIER_ACRONYM, score: -acronymIndex * 10 - acronym.length }

  return { tier: TIER_TERMS, score: -name.length }
}

// match tier first, then frecency, then the fine score, then the name; index as in entryKeys
function sortedEntries(values, query, hiddenCallback, rankCallback, index) {
  console.assert(typeof values !== "string", "sortedEntries: takes the entries, not", values)
  var q = String(query || "").trim().toLowerCase()
  var terms = queryTerms(q)
  var rows = []

  for (var i = 0; i < values.length; i++) {
    var entry = values[i]
    if (!entry || entry.noDisplay) continue
    if (hiddenCallback && hiddenCallback(entry)) continue
    var name = entryName(entry)
    if (!name) continue
    var match = q ? keysMatch(entryKeys(entry, index), q, terms) : { tier: 0, score: 0 }
    if (!match) continue
    rows.push({ entry: entry, tier: match.tier, score: match.score, rank: rankCallback ? rankCallback(entry) : 0, key: name.toLowerCase() })
  }

  console.assert(rows.length <= values.length, "sortedEntries: an entry is listed twice", rows.length, values.length)
  rows.sort(function(a, b) {
    if (a.tier !== b.tier) return b.tier - a.tier
    if (a.rank !== b.rank) return b.rank - a.rank
    if (a.score !== b.score) return b.score - a.score
    if (a.key < b.key) return -1
    if (a.key > b.key) return 1
    return 0
  })

  return rows.map(function(r) { return r.entry })
}

var FRECENCY_BUCKETS = [[86400000, 4], [604800000, 2], [2592000000, 1]]
var FRECENCY_STALE_WEIGHT = 0.5
var FRECENCY_MAX_ENTRIES = 200

function frecencyRank(record, now) {
  console.assert(now > 0, "frecencyRank: no time", now)
  if (!record || !(record.n > 0)) return 0
  var age = Math.max(0, now - (Number(record.t) || 0))
  console.assert(FRECENCY_BUCKETS[FRECENCY_BUCKETS.length - 1][1] > FRECENCY_STALE_WEIGHT,
    "frecencyRank: a stale launch outranks a recent one")
  for (var i = 0; i < FRECENCY_BUCKETS.length; i++)
    if (age < FRECENCY_BUCKETS[i][0]) return record.n * FRECENCY_BUCKETS[i][1]
  return record.n * FRECENCY_STALE_WEIGHT
}

function frecencyBump(map, id, now) {
  console.assert(id !== "", "frecencyBump: no entry")
  console.assert(now > 0, "frecencyBump: no time", now)
  var next = Object.assign({}, map)
  var prev = next[id]
  next[id] = { n: (prev && prev.n > 0 ? prev.n : 0) + 1, t: now }
  var keys = Object.keys(next)
  if (keys.length > FRECENCY_MAX_ENTRIES) {
    keys.sort(function(a, b) { return (next[b].t || 0) - (next[a].t || 0) })
    for (var i = FRECENCY_MAX_ENTRIES; i < keys.length; i++) delete next[keys[i]]
  }
  return next
}

function escapeHtml(value) {
  var escaped = String(value || "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
  console.assert(!escaped.includes("<"), "escapeHtml: leaves a tag open", escaped)
  console.assert(!escaped.includes(">"), "escapeHtml: leaves a tag open", escaped)
  return escaped
}

function matchIndices(text, query) {
  var t = String(text || "").toLowerCase()
  var q = String(query || "").toLowerCase().replace(/\s+/g, "")
  var out = []
  if (!q) return out
  var at = t.indexOf(q)
  if (at >= 0) {
    for (var i = 0; i < q.length; i++) out.push(at + i)
    return out
  }
  var j = 0
  for (var k = 0; k < t.length && j < q.length; k++) {
    if (t.charAt(k) === q.charAt(j)) { out.push(k); j++ }
  }
  console.assert(j <= q.length, "matchIndices: matches past the query", j)
  console.assert(out.length === j, "matchIndices: a letter without its place", out)
  return j === q.length ? out : []
}

function highlight(text, query, color) {
  console.assert(color !== undefined, "highlight: no color")
  console.assert(!String(color).includes("\""), "highlight: the color would end its attribute", color)
  var s = String(text || "")
  var hits = matchIndices(s, query)
  if (hits.length === 0) return escapeHtml(s)
  var set = {}
  for (var i = 0; i < hits.length; i++) set[hits[i]] = true
  var out = ""
  for (var k = 0; k < s.length; k++) {
    var ch = escapeHtml(s.charAt(k))
    out += set[k] ? "<b><font color=\"" + color + "\">" + ch + "</font></b>" : ch
  }
  return out
}
