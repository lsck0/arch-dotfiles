.pragma library

// the reminder grammar the overlay and the launcher share; capture.nu's minutes-of and clock-next read the same words
var UNIT = "(?:m|min|mins|minutes)"
var DURATION = new RegExp("^(?:(\\d+)h)?(?:(\\d+)" + UNIT + "?)?$", "i")
var UNIT_WORD = new RegExp("^" + UNIT + "$", "i")
var CLOCK = /^([01]?\d|2[0-3]):([0-5]\d)$/

// what the overlay and the launcher answer to a first word that is neither
var WHEN_HINT = "a duration or time first: 90, 10m, 2h, 1h30m, 15:00"

// 90, 10m, 10min, 2h, 1h30m: whole minutes, 0 when it is not a duration
function minutesOf(word) {
  var match = DURATION.exec(String(word || ""))
  var minutes = match ? Number(match[1] || 0) * 60 + Number(match[2] || 0) : 0
  console.assert(minutes >= 0, "minutesOf: a duration below nothing", minutes)
  console.assert(Number.isInteger(minutes) || minutes > Number.MAX_SAFE_INTEGER, "minutesOf: not whole minutes", minutes)
  return minutes
}

// 15:00, 9:05: the next time the clock reads it after now (today, else tomorrow), null when it is not a clock time
function clockNext(word, now) {
  var match = CLOCK.exec(String(word || ""))
  if (!match) return null
  console.assert(!isNaN(now.getTime()), "clockNext: now is no time", now)
  var at = new Date(now.getFullYear(), now.getMonth(), now.getDate(), Number(match[1]), Number(match[2]), 0, 0)
  if (at.getTime() <= now.getTime()) at.setDate(at.getDate() + 1)
  console.assert(at.getTime() > now.getTime(), "clockNext: the next time has passed", at)
  console.assert(at.getTime() - now.getTime() <= 25 * 3600000, "clockNext: the next time is over a day off", at)
  console.assert(at.getMinutes() === Number(match[2]), "clockNext: another minute than typed", at)
  return at
}

// reminder.nu's leading arguments for a duration or clock word, [] when it is neither
function whenArgs(word, now) {
  var clock = clockNext(word, now)
  if (clock) return ["at", String(Math.floor(clock.getTime() / 1000))]
  console.assert(!CLOCK.test(String(word || "")), "whenArgs: a clock time read as a duration")
  var minutes = minutesOf(word)
  return minutes > 0 ? [String(minutes)] : []
}

// 15:00 stays as typed, a duration reads in minutes
function whenLabel(word) {
  console.assert(CLOCK.test(String(word || "")) || minutesOf(word) > 0, "whenLabel: neither a duration nor a clock time", word)
  return CLOCK.test(String(word || "")) ? String(word) : minutesOf(word) + "m"
}

// the duration or time as the first word, then the name; "10 min tea" with the unit apart still reads as 10 minutes
function parseEntry(text) {
  var words = String(text || "").trim().split(/\s+/)
  if (words.length > 1 && /^[0-9]+$/.test(words[0]) && UNIT_WORD.test(words[1])) words.splice(0, 2, words[0] + words[1])
  if (!CLOCK.test(words[0]) && minutesOf(words[0]) <= 0) return null
  var entry = { when: words[0], name: words.slice(1).join(" ") }
  console.assert(entry.when !== "", "parseEntry: an entry without a time")
  console.assert(!/\s/.test(entry.when), "parseEntry: the time is more than one word", entry.when)
  return entry
}

// end of flags before the name: a name such as "--call mom" stays the name
function reminderArgs(when, name, now) {
  var args = whenArgs(when, now)
  console.assert(args.length <= 2, "reminderArgs: more than one leading time", args.length)
  console.assert(args.every(function(arg) { return arg.charAt(0) !== "-" }), "reminderArgs: a time that reads as a flag", args)
  var text = String(name || "").trim()
  if (args.length > 0 && text.length > 0) args.push("--", text)
  console.assert(args.length === 0 || args.indexOf("--") === args.length - 2 || text === "", "reminderArgs: the name can read as a flag", args.length)
  return args
}
