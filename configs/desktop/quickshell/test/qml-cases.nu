# The shell's JS and QML unit tests, one TestCase each, run together by desktop.test.nu through qml-test.nu.

export const UTIL_TEST = r#'
import QtQuick
import QtTest
import utiltest
import "utiltest/Palette.js" as Palette

TestCase {
  name: "util"

  function test_word_delete() {
    compare(Util.wordDelete("hello world"), "hello ")
    compare(Util.wordDelete("hello world  "), "hello ")
    compare(Util.wordDelete("foo.bar"), "foo.")
    compare(Util.wordDelete("foo..."), "foo")
    compare(Util.wordDelete("+tag"), "+")
    compare(Util.wordDelete(""), "")
    compare(Util.wordStart("ab cd", 2), 0)
    verify(Util.isWordDelete(Qt.Key_W, Qt.ControlModifier))
    verify(Util.isWordDelete(Qt.Key_Backspace, Qt.ControlModifier))
    verify(!Util.isWordDelete(Qt.Key_W, Qt.NoModifier))
  }

  function test_map_copies() {
    var base = { a: 1, b: 2 }
    compare(Util.mapSet(base, "c", 3).c, 3)
    verify(!("b" in Util.mapWithout(base, "b")))
    compare(base.b, 2)
  }

  function test_parse_object() {
    compare(Util.parseObject("{\"a\": 1}").a, 1)
    compare(Object.keys(Util.parseObject("")).length, 0)
    compare(Object.keys(Util.parseObject("[1]")).length, 0)
    compare(Object.keys(Util.parseObject("{broken")).length, 0)
  }

  function test_alpha() {
    compare(Util.alpha("#ff0000", 0.5).a, 0.5)
    compare(Util.alpha("#ff0000", 0.5).r, 1)
    compare(Util.alpha("#ff0000", 2).a, 1)
    compare(Util.alpha("#ff0000", -1).a, 0)
    compare(Util.alpha("#ff0000", undefined).a, 0)
    compare(Util.alpha(null, 1).r, 0)
  }

  function test_bytes() {
    compare(Util.bytes(0), "0B")
    compare(Util.bytes(340 * 1024), "340K")
    compare(Util.bytes(512 * Util.bytesPerMib), "512M")
    compare(Util.bytes(1.5 * Util.bytesPerMib), "1.5M")
    compare(Util.bytes(29.5 * Util.bytesPerGib), "29.5G")
    compare(Util.bytes(undefined), "0B")
    compare(Util.bytesOf(29.5 * Util.bytesPerGib, 60 * Util.bytesPerGib), "29.5/60G")
    compare(Util.bytesOf(512 * Util.bytesPerMib, 8 * Util.bytesPerGib), "0.5/8G")
    compare(Util.bytesOf(60 * Util.bytesPerGib, 60 * Util.bytesPerGib), "60.0/60G")
  }

  function test_count() {
    compare(Util.count(0, "reminder"), "0 reminders")
    compare(Util.count(1, "reminder"), "1 reminder")
    compare(Util.count(2, "reminder"), "2 reminders")
  }

  function test_completion() {
    compare(Util.completion("wo", ["work", "workout", "home"]), "work")
    compare(Util.completion("ho", ["work", "home"]), "home")
    compare(Util.completion("x", ["work"]), "x")
    compare(Util.completion("", []), "")
  }

  readonly property var knobs: ({
    backgroundValueMin: Palette.BG_VALUE_MIN, backgroundValueMax: Palette.BG_VALUE_MAX,
    lightLuminance: Palette.LIGHT_LUMINANCE, foregroundContrast: 7, accentMinSaturation: 0.7, accentMinValue: 0.62,
    accentContrast: 3, urgentMinSaturation: 0.55, urgentMinValue: 0.55, urgentContrast: 3, mutedContrast: 1.9,
    accent2Contrast: 3, urgentMinApart: 40, urgentMaxTurn: 20, surfaceLift: 0.04,
    textContrast: Palette.TEXT_RATIO, urgentRed: "#c0392b"
  })
  readonly property var fallback: ({
    background: "#0b0e14", foreground: "#bfbdb6", accent: "#39bae6", accent2: "#ffb454", urgent: "#f07178",
    muted: "#565b66"
  })

  function wal(bg, fg, c1, c4) {
    return { special: { background: bg, foreground: fg },
      colors: { color1: c1, color2: "#2C8A89", color3: "#894547", color4: c4, color5: "#AE6B6E", color6: "#DBD3B2",
        color8: "#9D9678" } }
  }

  function readable(p, role) {
    for (const bg of [p.background, p.surface])
      verify(Palette.contrast(Palette.hexToRgb(p[role]), Palette.hexToRgb(bg)) >= Palette.TEXT_RATIO,
        role + " " + p[role] + " on " + bg)
  }

  function test_derived_palette_data() {
    return [
      { tag: "teal color1, dark", raw: wal("#0A1115", "#F5ECCA", "#417A8D", "#2F86A3") },
      { tag: "teal color1, light", raw: wal("#EEEAD9", "#0A1115", "#417A8D", "#2F86A3") },
      { tag: "gruvbox-light", raw: wal("#fbf1c7", "#3c3836", "#cc241d", "#3d7678") }
    ]
  }

  function test_derived_palette(data) {
    const p = Palette.conditionPalette(data.raw, fallback, knobs)
    const hue = Palette.hueDeg(Palette.hexToRgb(p.urgent))
    verify(hue >= Palette.URGENT_HUE_MIN_DEG || hue <= Palette.URGENT_HUE_MAX_DEG, "urgent " + p.urgent + " is red")
    readable(p, "accentText")
    readable(p, "textDim")
    verify(Palette.contrast(Palette.hexToRgb(p.textDim), Palette.hexToRgb(p.background))
      < Palette.contrast(Palette.hexToRgb(p.foreground), Palette.hexToRgb(p.background)), "textDim below foreground")
  }

  function test_vivify_keeps_text_contrast() {
    const bg = Palette.hexToRgb("#fbf1c7")
    const color4 = Palette.hexToRgb("#3d7678")
    verify(Palette.passes(color4, bg, Palette.TEXT_RATIO))
    verify(Palette.passes(Palette.vivifyOn(bg, color4, 0.7, 0.62, Palette.TEXT_RATIO), bg, Palette.TEXT_RATIO))
  }
}
'#

export const CLIPBOARD_TEST = r#'
import QtQuick
import QtTest
import "ClipboardHistory.js" as ClipboardHistory

TestCase {
  name: "clipboard"

  function test_stamp_round_trip() {
    var history = ClipboardHistory.addEntry([], { type: "text", text: "a" }, 10, 1000)
    compare(history[0].addedMs, 1000)
    var loaded = ClipboardHistory.parseHistory(JSON.stringify(history))
    compare(loaded[0].addedMs, 1000)
    verify(!ClipboardHistory.stampUnstamped(loaded, 5000))
    compare(loaded[0].addedMs, 1000)
  }

  function test_unstamped_counts_from_load() {
    var loaded = ClipboardHistory.parseHistory(JSON.stringify([{ type: "text", text: "old" }, "bare"]))
    verify(ClipboardHistory.stampUnstamped(loaded, 5000))
    compare(loaded.map(function (e) { return e.addedMs }).join(","), "5000,5000")
  }

  // the load boundary: whatever the file holds, the history is an array of normalized entries
  function test_corrupt_history_loads_empty() {
    var entry = { type: "text", text: "a" }
    for (const raw of [JSON.stringify(entry), "null", "7", JSON.stringify("text"), "not json", ""])
      compare(ClipboardHistory.parseHistory(raw).length, 0)
    compare(ClipboardHistory.parseHistory(JSON.stringify([null, 7, { type: "bogus" }, entry])).length, 1)
  }

  function test_recopy_refreshes() {
    var history = ClipboardHistory.addEntry([], { type: "text", text: "a" }, 10, 1000)
    history = ClipboardHistory.addEntry(history, { type: "text", text: "b" }, 10, 2000)
    history = ClipboardHistory.addEntry(history, { type: "text", text: "a" }, 10, 3000)
    compare(history.map(function (e) { return e.text + e.addedMs }).join(","), "a3000,b2000")
  }

  function test_open_target() {
    compare(ClipboardHistory.openTarget(" https://example.org/a?b=1 "), "https://example.org/a?b=1")
    compare(ClipboardHistory.openTarget("/home/user/file name.pdf"), "/home/user/file name.pdf")
    for (const text of ["file:///etc/passwd", "javascript:alert(1)", "ssh://host", "rm -rf ~", "relative/path", "/a\n/b", "http://a b", ""])
      compare(ClipboardHistory.openTarget(text), "")
  }

  function test_expire() {
    var history = [
      { type: "text", text: "new", addedMs: 900 },
      { type: "image", path: "/run/x.png", mime: "image/png", addedMs: 500 },
      { type: "text", text: "old", addedMs: 100 }
    ]
    compare(ClipboardHistory.expireEntries(history, 1000, 600).length, 2)
    compare(ClipboardHistory.expireEntries(history, 1100, 600).map(function (e) { return e.addedMs }).join(","), "900")
    compare(ClipboardHistory.expiryDueMs(history, 400, 600), 300)
    compare(ClipboardHistory.expiryDueMs(history, 2000, 600), 0)
    compare(ClipboardHistory.expiryDueMs([], 2000, 600), -1)
  }
}
'#

export const IMAGE_PICKER_TEST = r#'
import QtQuick
import QtTest
import "ImagePickerModel.js" as Model

TestCase {
  name: "image-picker"

  // five by Ann, two artists with one each, in the scan order list.nu prints
  readonly property var images: Model.loadRows(["ann-a", "ann-b", "ann-c", "ann-d", "ann-e", "bo-night-sea", "cy-x"]
    .map(function(name) { return "/w/" + name + ".jpg\t/t/" + name + ".jpg\t\t" + { ann: "Ann Lee", bo: "Bo", cy: "Cy" }[name.split("-")[0]] }).join("\n"))

  function test_rows() {
    compare(images.length, 7)
    compare(images[0].artist, "Ann Lee")
    compare(Model.pickFor(images[0]), "/w/ann-a.jpg")
    compare(Model.pickFor(Model.loadRows("/w/x.jpg\t/t/x.jpg\tnord\tBo")[0]), "nord")
    compare(Model.loadRows("/a/x.jpg\n/b/x.jpg\n\n").length, 1)
    var credited = Model.loadRows("/w/al-lake.jpg\t/t/a.jpg\t\tAl\tLake, Dawn")[0]
    compare(Model.labelForImage(credited), "Lake, Dawn")
    compare(Model.matches(credited, ["dawn"]), true)
    compare(Model.labelForImage(Model.loadRows("/w/al-lake.jpg\t/t/a.jpg\t\tAl\t")[0]), "Al Lake")
    compare(Model.labelForImage(Model.loadRows("/w/x.jpg\t/t/x.jpg\tnord\tBo\tSea")[0]), "Nord")
    compare(Model.indexOfPick(images, "/w/bo-night-sea.jpg"), 5)
    compare(Model.indexOfPick(images, ""), 0)
  }

  function test_filter_words_in_any_order() {
    verify(Model.matches(images[5], ["sea", "bo"]))
    verify(Model.matches(images[0], ["lee", "ann"]))
    verify(!Model.matches(images[5], ["sea", "ann"]))
  }

  function test_recent_tiles() {
    const recent = Model.loadRecent(["theme\tnord\t/t/n.jpg\t{\"special\":{}}", "theme\tvoid\t/t/v.jpg\tbroken", "theme\ta\t/t/a.jpg\t",
      "theme\tb\t/t/b.jpg\t", "theme\tc\t/t/c.jpg\t", "wallpaper\t/w/ann-lee-sea.jpg\t/t/s.jpg\t"].join("\n"))
    compare(recent[0].label, "Nord")
    verify(recent[0].palette !== null)
    compare(recent[1].palette, null)
    compare(recent[5].label, "Ann Lee Sea")
    const tiles = Model.recentTiles(recent, ["/w/other.jpg", "void"], 3)
    compare(tiles.map(function(tile) { return tile.pick }), ["/w/ann-lee-sea.jpg", "nord", "a", "b"])
    compare(tiles.map(function(tile) { return tile.slot }), [0, 1, 2, 3])
    compare(Model.recentTiles(recent, ["/w/ann-lee-sea.jpg", ""], 3).length, 3)
    compare(Model.recentTiles([], ["", ""], 3).length, 0)
  }
}
'#

export const NOTIFICATIONS_TEST = r#'
import QtQuick
import QtTest
import "NotificationLogic.js" as NotificationLogic

TestCase {
  name: "notifications"

  function test_hidden_action() {
    verify(NotificationLogic.isHiddenAction("mail-mark-read", "Mark as read"))
    verify(NotificationLogic.isHiddenAction("anything", "Mark as Read"))
    verify(NotificationLogic.isHiddenAction("mark", ""))
    verify(NotificationLogic.isHiddenAction("reply", "Reply"))
    verify(NotificationLogic.isHiddenAction("inline-reply", ""))
    verify(NotificationLogic.isHiddenAction("anything", "Reply"))
    verify(!NotificationLogic.isHiddenAction("answer", "Answer call"))
    verify(!NotificationLogic.isHiddenAction("default", "Open"))
  }

  function test_snapshot_app() {
    compare(NotificationLogic.snapshotOf({ id: 1, appName: "Telegram Desktop" }, 5, "Telegram").app, "Telegram Desktop")
    compare(NotificationLogic.snapshotOf({ id: 1, appName: "", desktopEntry: "org.telegram.desktop" }, 5, "Telegram").app, "Telegram")
    compare(NotificationLogic.snapshotOf({ id: 1, appName: "", desktopEntry: "org.telegram.desktop" }, 5, "").app, "org.telegram.desktop")
    compare(NotificationLogic.snapshotOf({ id: 1, appName: "notify-send", desktopEntry: "timeshift" }, 5, "Timeshift").app, "Timeshift")
    compare(NotificationLogic.snapshotOf({ id: 1, appName: "notify-send" }, 5, "").app, "notify-send")
    compare(NotificationLogic.snapshotOf({ id: 1, appIcon: "gtk-dialog-info" }, 5, "", "").appIcon, "dialog-info")
    compare(NotificationLogic.snapshotOf({ id: 1, appIcon: "" }, 5, "", "timeshift").appIcon, "timeshift")
    compare(NotificationLogic.replacementSnapshot({ id: 9, appName: "" }, 3, 5, "ZapZap").app, "ZapZap")
  }

  function test_history_list() {
    var entry = function(id, t) { return JSON.stringify({ originalId: id, timestamp: t }) }
    var raw = [entry(1, 10), entry(2, 30), entry(1, 10), "not json", "[1]", "", entry(3, 20)].join("\n")
    var rows = NotificationLogic.historyList(raw)
    compare(rows.length, 3)
    compare(rows.map(function(r) { return r.timestamp }).join(","), "30,20,10")
    compare(NotificationLogic.historyList("").length, 0)
  }

  function test_persistable_popup_images() {
    var dirs = NotificationLogic.imageSourceDirs("/home/u", "/run/user/1000")
    var entry = { timestamp: 5, originalId: 7, appIcon: "file:///usr/share/icons/a.png", image: "file:///home/u/.ssh/id_ed25519" }
    var result = NotificationLogic.persistablePopup(entry, "/s/images/", dirs)
    compare(result.copies.length, 1)
    compare(result.copies[0].from, "/usr/share/icons/a.png")
    compare(result.entry.appIcon, "file:///s/images/5-7-appIcon")
    compare(result.entry.image, "")
    var temp = NotificationLogic.persistablePopup({ timestamp: 5, originalId: 7, image: "/tmp/.org.chromium.Chromium.x" }, "/s/images/", dirs)
    compare(temp.copies[0].from, "/tmp/.org.chromium.Chromium.x")
    var escaped = NotificationLogic.persistablePopup({ timestamp: 5, originalId: 7, image: "/tmp/../home/u/.ssh/id" }, "/s/images/", dirs)
    compare(escaped.copies.length, 0)
    compare(escaped.entry.image, "")
    var own = NotificationLogic.persistablePopup({ timestamp: 5, originalId: 7, image: "file:///s/images/5-7-image" }, "/s/images/", dirs)
    compare(own.copies.length, 0)
    compare(own.entry.image, "file:///s/images/5-7-image")
    var grabbed = NotificationLogic.persistablePopup({ timestamp: 5, originalId: 7, image: "file:///s/images/5-7-materialized.png" }, "/s/images/", dirs)
    compare(grabbed.copies.length, 0)
    compare(grabbed.entry.image, "file:///s/images/5-7-materialized.png")
    compare(NotificationLogic.persistablePopup({ timestamp: 5, originalId: 7, image: "file:///s/images/5-8-image" }, "/s/images/", dirs).entry.image, "")
    compare(NotificationLogic.persistablePopup({ appIcon: "dialog-info" }, "/s/images/", dirs).entry.appIcon, "dialog-info")
  }

  function test_parse_exec_argv() {
    compare(NotificationLogic.parseExecArgv(JSON.stringify(["xdg-open", "https://example.com"]))[1], "https://example.com")
    verify(NotificationLogic.parseExecArgv(JSON.stringify(["xdg-open", "http://example.com"])) === null)
    verify(NotificationLogic.parseExecArgv(JSON.stringify(["xdg-open", "https://x", "extra"])) === null)
    verify(NotificationLogic.parseExecArgv(JSON.stringify(["firefox", "https://x"])) === null)
    verify(NotificationLogic.parseExecArgv(JSON.stringify(["xdg-open", "https://e\u0001vil"])) === null)
    verify(NotificationLogic.parseExecArgv("not json") === null)
  }

  function test_strip_image_tags() {
    compare(NotificationLogic.stripImageTags("<img src=x>hello"), "hello")
    compare(NotificationLogic.stripImageTags("<i<img>mg src=x>hello"), "hello")
    compare(NotificationLogic.stripImageTags("plain text"), "plain text")
  }

  function test_styled_body() {
    compare(NotificationLogic.styledBody("a :3 \n\nb\r\n\r\n\n c\n"), "a :3<br/>b<br/>c")
    compare(NotificationLogic.styledBody("one\ntwo"), "one<br/>two")
  }

  function test_join_hyphens() {
    compare(NotificationLogic.joinHyphens("-xeu run-p1"), "-\u2060xeu run-\u2060p1")
    compare(NotificationLogic.joinHyphens("<a href=\"https://a-b\">a-b</a>"), "<a href=\"https://a-b\">a-\u2060b</a>")
  }

  function test_bypass_dnd() {
    verify(NotificationLogic.shouldBypassDnd({ appName: "quickshell-action", urgency: 0 }))
    verify(NotificationLogic.shouldBypassDnd({ appName: "alert", urgency: NotificationLogic.URGENCY_CRITICAL }))
    verify(NotificationLogic.shouldBypassDnd({ appName: "notify-send", urgency: NotificationLogic.URGENCY_CRITICAL }))
    verify(!NotificationLogic.shouldBypassDnd({ appName: "alert", urgency: 1 }))
    verify(!NotificationLogic.shouldBypassDnd({ appName: "Telegram", urgency: NotificationLogic.URGENCY_CRITICAL }))
    verify(!NotificationLogic.isEphemeralApp("alert"))
    verify(NotificationLogic.shouldBypassDnd({ appName: "toggles", urgency: NotificationLogic.URGENCY_CRITICAL }))
    verify(!NotificationLogic.shouldBypassDnd({ appName: "toggles", urgency: 1 }))
    for (const app of ["oomd", "systemd", "dotfiles"]) {
      verify(NotificationLogic.shouldBypassDnd({ appName: app, urgency: NotificationLogic.URGENCY_CRITICAL }))
      verify(!NotificationLogic.shouldBypassDnd({ appName: app, urgency: 1 }))
    }
    verify(NotificationLogic.isEphemeralApp("toggles"))
  }

  function test_archives_on_close() {
    verify(!NotificationLogic.archivesOnClose({ app: "toggles", urgency: 1 }))
    verify(NotificationLogic.archivesOnClose({ app: "toggles", urgency: NotificationLogic.URGENCY_CRITICAL }))
    verify(NotificationLogic.archivesOnClose({ app: "quickshell-action", urgency: 0 }))
    verify(NotificationLogic.archivesOnClose({ app: "notify-send", urgency: 1 }))
    verify(NotificationLogic.archivesOnClose({ app: "Telegram", urgency: 1 }))
    verify(NotificationLogic.archivesOnClose(null))
    verify(!NotificationLogic.archivesOnClose({ app: "dotfiles", urgency: NotificationLogic.URGENCY_CRITICAL, transient: true }))
  }

  function test_transient_hint() {
    verify(NotificationLogic.snapshotOf({ id: 1, hints: { transient: true } }, 5, "").transient)
    verify(!NotificationLogic.snapshotOf({ id: 1, hints: {} }, 5, "").transient)
    verify(!NotificationLogic.snapshotOf({ id: 1 }, 5, "").transient)
    verify(NotificationLogic.historyEntry({ transient: true }).transient)
  }
}
'#

export const APPSEARCH_TEST = r#'
import QtQuick
import QtTest
import "AppSearch.js" as AppSearch

TestCase {
  name: "appsearch"

  readonly property var entries: [
    { id: "io.github.ProtonVPN", name: "Proton VPN" },
    { id: "proton-mail", name: "Proton Mail" },
    { id: "org.gnome.Nautilus", name: "Files" },
    { id: "firefox", name: "Firefox" },
    { id: "tracy", name: "Tracy", comment: "profiler for code" },
    { id: "code-oss", name: "Code - OSS" }
  ]
  readonly property var launches: ({ "proton-mail": 28, "io.github.ProtonVPN": 2, "firefox": 9, "tracy": 50 })

  function order(query) {
    return AppSearch.sortedEntries(entries, query, null, function(e) { return launches[e.id] || 0 })
      .map(function(e) { return e.name })
  }

  function test_order_data() {
    return [
      { tag: "frecency within a name prefix", query: "pro", want: ["Proton Mail", "Proton VPN", "Tracy"] },
      { tag: "frecency within a name prefix, fi", query: "fi", want: ["Firefox", "Files", "Tracy"] },
      { tag: "a name prefix above a used comment match", query: "code", want: ["Code - OSS", "Tracy"] },
      { tag: "no query: frecency, then name", query: "", want: ["Tracy", "Proton Mail", "Firefox", "Proton VPN", "Code - OSS", "Files"] }
    ]
  }

  function test_order(data) {
    compare(JSON.stringify(order(data.query)), JSON.stringify(data.want))
  }

  function test_no_match() {
    compare(order("zzz").length, 0)
  }
}
'#

# imports SchemaCases.js, which desktop.test.nu writes from its dot set argument cases
export const SCHEMA_TEST = r#'
import QtQuick
import QtTest
import "Schema.js" as Schema
import "SchemaCases.js" as SchemaCases

TestCase {
  name: "schema"
  readonly property var cases: SchemaCases.CASES

  function test_encode() {
    for (let i = 0; i < cases.length; i++) console.log("ARG " + JSON.stringify(Schema.encode({ type: cases[i].type }, cases[i].value)))
  }

  function test_filesize() {
    var o = { type: "filesize" }
    compare(Schema.toText(o, 2147483648), "2GiB")
    compare(Schema.toText(o, 1000), "1000B")
    compare(Schema.fromText(o, "2GiB"), 2147483648)
    compare(Schema.fromText(o, "1.5 gb"), 1500000000)
    compare(Schema.fromText(o, "512"), 512)
    compare(Schema.fromText(o, "lots"), undefined)
  }

  function test_sliderable() {
    verify(Schema.sliderable({ type: "int", min: 0, max: 100 }))
    verify(Schema.sliderable({ type: "float", min: -1, max: 1 }))
    verify(!Schema.sliderable({ type: "int", min: 60 }))
    verify(!Schema.sliderable({ type: "string", min: 0, max: 1 }))
  }

  function test_nullable() {
    compare(Schema.fromText({ type: "string", nuType: "string?" }, ""), null)
    compare(Schema.fromText({ type: "string", nuType: "string" }, ""), "")
    compare(Schema.fromText({ type: "int", nuType: "int?" }, " "), null)
    compare(Schema.fromText({ type: "string", nuType: "string?" }, "de"), "de")
  }

  // an entry typed into a list<int> lands as a number, so dot set reads the list back as list<int>
  function test_list_entry() {
    var ints = { type: "list", nuType: "list<int>" }
    compare(Schema.listEntry(ints, " 9004 "), 9004)
    compare(Schema.listEntry(ints, "9.5"), undefined)
    compare(Schema.listEntry(ints, "x"), undefined)
    compare(Schema.listEntry({ type: "list", nuType: "list<float>?" }, "0.5"), 0.5)
    compare(Schema.listEntry({ type: "list", nuType: "list<string>" }, " a b "), "a b")
    compare(Schema.listEntry({ type: "list", nuType: "list<path>" }, " "), undefined)
  }

  function test_system() {
    var status = { generation: "Generation: 7", checks: [{ level: "FAIL", check: "failures", text: "x" }],
      migrations_pending: ["0001-a"], system_pending: [], pending_apply: [],
      drift: [{ module: "core/btop", target: "/h/.config/btop/btop.conf", drift: "changed" }] }
    var rows = Schema.systemEntries(status, "")
    var kinds = rows.map(function (r) { return r.kind }).join(",")
    compare(kinds, "header,action,action,action,action,header,drift,header,check,check,check")
    compare(rows[10].level, "FAIL")
    compare(rows[8].text, "7")
    var ordered = Schema.systemEntries({ checks: [{ level: "ok", check: "a", text: "" }, { level: "note", check: "b", text: "" },
      { level: "FAIL", check: "d", text: "", pending: true }, { level: "FAIL", check: "c", text: "" }] }, "")
    compare(ordered.filter(function (r) { return r.kind === "check" && r.name !== "generation" })
      .map(function (r) { return r.level }).join(","), "FAIL,todo,note,ok")
    var drift = rows[6]
    var adopt = Schema.systemCommand("dot", drift, "adopt")
    compare(adopt.slice(0, 2).join(" "), "sh -c")
    compare(adopt.slice(3).join(" "), "dot /h/.config/btop/btop.conf core/btop")
    compare(Schema.systemCommand("dot", drift, "reset").join(" "), "dot module reset /h/.config/btop/btop.conf")
    compare(Schema.systemCommand("dot", rows[1], "").join(" "), "dot sync")
    compare(Schema.systemEntries(status, "btop").filter(function (r) { return r.kind === "drift" }).length, 1)
    compare(Schema.systemEntries(null, "")[0].kind, "header")
    var term = Schema.terminalCommand(["dot", "it's"], "dot sync")
    compare(term.slice(0, 5).join(" "), "app2unit -T -- bash -c")
    console.log("TERM " + term[5])
  }

  function test_sections() {
    var modules = [{ name: "base/a", options: [{ key: "x" }] }, { name: "core/b", options: [] }]
    var ids = function (list) { return list.map(function (s) { return s.id }).join(",") }
    compare(ids(Schema.sections(modules, [], "", null)), ":toggles,#base,base/a")
    compare(ids(Schema.sections(modules, [], "zzz", { checks: [] })), ":toggles,:system,#base,base/a")
    compare(ids(Schema.sections(modules, [], "", null, machine())), "platform,:toggles,#base,base/a")
    compare(Schema.sections(modules, [], "homelab", null, machine())[0].count, 1)
    var loose = modules.concat([{ name: "scripts", options: [{ key: "y" }] }])
    compare(ids(Schema.sections(loose, [], "", null)), ":toggles,scripts,#base,base/a")
  }

  // dot set --json's platform section: the top keys without a header, then the facts under theirs
  function machine() {
    return Schema.moduleNormalize({ name: "platform", label: "luca-pc", options: [
      { key: "hostname", type: "string", fixed: true, source: "platform", scope: "machine", group: "", value: "pc" },
      { key: "groups", type: "list<string>", nonempty: true, choices: ["base", "core"], source: "platform", scope: "machine", group: "" },
      { key: "facts.homelab", type: "bool", source: "default", scope: "machine", group: "facts", apply: "apply" }
    ] })
  }

  function test_machine() {
    var m = machine()
    var rows = Schema.rows([], [], "platform", "", null, m)
    compare(rows.map(function (r) { return r.id }).join(","), "platform.hostname,platform.groups,#platform/facts,platform.facts.homelab")
    compare(rows[0].option.type, "fixed")
    verify(!Schema.resettable(rows[0].option))
    compare(rows[1].option.type, "multi")
    verify(Schema.resettable(rows[1].option))
    compare(Schema.choicePicked(rows[1].option, ["core"], "base").join(","), "base,core")
    var opt = Object.assign({}, rows[1].option, { value: ["core", "base"] })
    var off = Schema.choicePicked(opt, opt.value, "core")
    compare(Schema.choicePicked(opt, off, "core").join(","), "core,base")
    compare(Schema.choicePicked(rows[1].option, ["core", "base"], "core").join(","), "base")
    compare(Schema.choicePicked(rows[1].option, ["base"], "base").join(","), "base")
    compare(Schema.choicePicked({ type: "multi" }, ["a"], "a").length, 0)
    compare(Schema.choicePicked({ type: "enum" }, "a", "b"), "b")
    compare(Schema.adjusted(rows[1].option, ["core"], 1), undefined)
    var hits = Schema.rows([], [], "", "homelab", null, m)
    compare(hits[0].text, "MACHINE")
    compare(hits[1].id, "platform.facts.homelab")
    compare(Schema.strongestApply([{ apply: "packages" }, { apply: "apply" }]), "apply")
  }

  // status.nu's records as rows: an unavailable one hidden, a broken one kept, showing [error]; a switch only an
  // off/on record, rows by label, an options toggle under its own header
  function test_toggles() {
    var t = function (name, label, state, states, available) {
      return { name: name, label: label, state: state, text: state, states: states, on: false, available: available }
    }
    var toggles = [
      t("wifi", "Wi-Fi", "on", ["off", "on"], true), t("mobile", "Mobile", "off", ["off", "on"], false),
      t("route", "route", "error", [], true), t("powermode", "Power mode", "auto", ["auto", "balanced"], true),
      Object.assign(t("font", "Font", "x", [], true), { options: [{ key: "family", type: "string" }] })
    ]
    var rows = Schema.toggleEntries(toggles, "")
    compare(rows.map(function (r) { return r.id }).join(","), ":toggles.powermode,:toggles.route,:toggles.wifi,#:toggles/font,:toggles.font.family")
    verify(Schema.toggleIsSwitch(toggles[0]))
    verify(!Schema.toggleIsSwitch(toggles[2]))
    verify(!Schema.toggleIsSwitch(toggles[3]))
    compare(rows[4].option.toggle, "font")
    compare(Schema.toggleEntries(toggles, "wi-fi").length, 1)
    compare(Schema.toggleEntries(toggles, "mobile").length, 0)
    compare(Schema.toggleEntries([], "").length, 0)
    // a radio whose probe failed (NetworkManager down): shown as [error], never as a switch that is off
    var broken = Schema.toggleEntries([t("wifi", "Wi-Fi", "error", [], true)], "")
    compare(broken.length, 1)
    verify(!Schema.toggleIsSwitch(broken[0].toggle))
    // a broken options verb: its error under the toggle's header, found by the toggle's name
    var failed = [Object.assign(t("font", "Font", "x", [], true), { options: [], options_error: "options exited 1" })]
    var errorRows = Schema.toggleEntries(failed, "")
    compare(errorRows.map(function (r) { return r.kind + ":" + (r.text || "") }).join(","), "header:Font,check:options exited 1")
    compare(errorRows[1].level, "FAIL")
    compare(Schema.toggleEntries(failed, "font").length, 2)
    compare(Schema.toggleEntries(failed, "wi-fi").length, 0)
  }

  function test_type() {
    compare(Schema.typeOf({ type: "filesize?" }), "filesize")
    compare(Schema.typeOf({ type: "list<record>?" }), "json")
    compare(Schema.typeOf({ type: "string?", choices: ["a"] }), "enum")
    compare(Schema.typeOf({ type: "list<string>", choices: ["a"] }), "multi")
    compare(Schema.typeOf({ type: "list<string>", choices: ["a"], ordered: true }), "sequence")
    var named = { type: "multi", choices: ["x@y", "z"], choice_labels: { "x@y": "Named" } }
    compare(Schema.choiceLabel(named, "x@y"), "Named")
    compare(Schema.choiceLabel(named, "z"), "z")
    compare(Schema.choiceLabel({}, ""), "(none)")
    compare(Schema.choicesMatching(named, "name").join(","), "x@y")
    compare(Schema.choicesMatching(named, "@y").join(","), "x@y")
    // fuzzy: letters in order across a name, the tighter and the substring first; prose only as a substring
    var bar = { choices: ["Workspaces", "Separator", "KeyboardLayout", "Network"] }
    compare(Schema.choicesMatching(bar, "kbl").join(","), "KeyboardLayout")
    compare(Schema.choicesMatching(bar, "work").join(","), "Workspaces,Network")
    compare(Schema.choicesMatching(bar, "zz").length, 0)
    verify(Schema.optionScore("brrgt", { name: "m" }, { key: "bar_right", doc: "x" }) >= 0)
    verify(Schema.optionScore("wdgt", { name: "m" }, { key: "k", doc: "Widgets" }) < 0)
    verify(Schema.optionScore("widg left", { name: "m" }, { key: "left", doc: "Widgets" }) >= 0)
    // scattered letters stay inside one word from its start: "light" is no hit in playwright, "effort" none across words
    verify(Schema.optionScore("light", { name: "programming/playwright" }, { key: "headless", label: "Headless browsers" }) < 0)
    verify(Schema.optionScore("effort", { name: "m" }, { key: "k", label: "Screens off in power saver after" }) < 0)
    // the module with the best hit leads: an exact label before a prefix in a module listed earlier
    var ranked = Schema.rows([Schema.moduleNormalize({ name: "a/x", options: [{ key: "k", type: "bool", label: "Effortless" }] }),
      Schema.moduleNormalize({ name: "b/y", options: [{ key: "effort", type: "string", label: "Effort" }] })], [], "", "effort", null)
    compare(ranked.map(function (r) { return r.id }).join(","), "#b/y,b/y.effort,#a/x,a/x.k")
    // a search of the list before a reload: scored again, not indexed past its end
    var one = [Schema.moduleNormalize({ name: "a/x", options: [{ key: "k", type: "bool", label: "Effortless" }] })]
    var two = one.concat([Schema.moduleNormalize({ name: "b/y", options: [{ key: "effort", type: "string", label: "Effort" }] })])
    var stale = Schema.search(one, [], "effort", null, null)
    compare(ids(Schema.rows(two, [], "", "effort", null, null, stale)), "#b/y,b/y.effort,#a/x,a/x.k")
    compare(Schema.sections(two, [], "effort", null, null, stale).length > 0, true)
    compare(Schema.choicePicked({ type: "sequence" }, ["a", "b"], "a").join(","), "a,b,a")
    compare(Schema.typeOf({ type: "string", fixed: true }), "fixed")
  }

  function ids(list) { return list.map(function (r) { return r.id }).join(",") }

  function mod(name, options) {
    return Schema.moduleNormalize({ name: name, options: options.map(function (o) { return Object.assign({ type: "bool" }, o) }) })
  }

  // scattered letters: too wide a spread is no hit, and any word or substring hit anywhere drops them all
  function test_fuzzy() {
    verify(Schema.optionScore("dpi", { name: "m" }, { key: "desktop_quotes_file" }) < 0)
    var modules = [mod("a/q", [{ key: "quotes_file", label: "Quotes file" }, { key: "bar_right", label: "Right" }]),
      mod("b/w", [{ key: "dpi", label: "Wine dpi" }])]
    compare(ids(Schema.rows(modules, [], "", "dpi", null)), "#b/w,b/w.dpi")
    compare(ids(Schema.rows(modules, [], "", "brrgt", null)), "#a/q,a/q.bar_right")
    var counts = Schema.sections(modules.concat([mod("c/d", [{ key: "dp_ix" }])]), [], "dpi", null)
      .filter(function (s) { return s.kind === "section" && s.count > 0 })
    compare(ids(counts), "b/w")
  }

  // labels lead docs and module names; enum values and a multi-state toggle's states match, a switch's off/on do not
  function test_search_fields() {
    var modules = [mod("a/x", [{ key: "k", label: "Gateways", doc: "routers and printers" }]),
      mod("b/y", [{ key: "p", label: "Printers" }]),
      mod("c/printing", [{ key: "page_size", label: "Paper size", type: "string" }]),
      mod("d/z", [{ key: "look", label: "Look", type: "string", choices: ["dark", "light"] }])]
    compare(ids(Schema.rows(modules, [], "", "printers", null)), "#b/y,b/y.p,#a/x,a/x.k")
    compare(ids(Schema.rows(modules, [], "", "printing", null)), "#c/printing,c/printing.page_size")
    compare(ids(Schema.rows(modules, [], "", "light", null)), "#d/z,d/z.look")
    var theme = { name: "theme-mode", label: "Theme", state: "dark", text: "dark", states: ["dark", "light"], available: true }
    var wifi = { name: "wifi", label: "Wi-Fi", state: "on", text: "on", states: ["off", "on"], available: true }
    compare(ids(Schema.toggleEntries([theme, wifi], "dark mode")), ":toggles.theme-mode")
    compare(ids(Schema.toggleEntries([theme, wifi], "light")), ":toggles.theme-mode")
    compare(Schema.toggleEntries([theme, wifi], "off").length, 0)
  }

  // a newcomer's word for what the options name otherwise
  function test_synonyms() {
    var modules = [mod("desktop/hyprland", [{ key: "idle_dpms_s", label: "Screens off after", group: "idle", type: "int" },
      { key: "autostart", label: "Autostart", type: "list<string>" }]),
      mod("core/locale", [{ key: "keyboard_options", label: "Keyboard options", doc: "xkb options, e.g. ctrl:nocaps", type: "string" }]),
      mod("desktop/printing", [{ key: "page_size", label: "Paper size", type: "string" }])]
    compare(ids(Schema.rows(modules, [], "", "screen timeout", null)), "#desktop/hyprland,desktop/hyprland.idle_dpms_s")
    compare(ids(Schema.rows(modules, [], "", "startup", null)), "#desktop/hyprland,desktop/hyprland.autostart")
    compare(ids(Schema.rows(modules, [], "", "caps lock", null)), "#core/locale,core/locale.keyboard_options")
    compare(ids(Schema.rows(modules, [], "", "printer", null)), "#desktop/printing,desktop/printing.page_size")
  }

  // the keybind list, wallpaper and theme pickers sit under quick toggles, found by the words a newcomer tries
  function test_launchers() {
    compare(ids(Schema.rows([], [], ":toggles", "", null)), "#:toggles/open,:toggles.open.keybinds,:toggles.open.wallpaper,:toggles.open.theme")
    compare(Schema.sections([], [], "", null)[0].count, 3)
    var first = function (q) { return Schema.rows([], [], "", q, null).filter(function (r) { return r.kind === "launch" }).map(function (r) { return r.name }).join(",") }
    compare(first("keybinds"), "keybinds")
    compare(first("shortcut"), "keybinds")
    compare(first("hotkeys"), "keybinds")
    compare(first("keybindings"), "keybinds")
    compare(first("help"), "keybinds")
    compare(first("wallpapers"), "wallpaper")
    compare(first("themes"), "theme")
    compare(first("background"), "wallpaper")
    compare(first("colors"), "theme")
    compare(first("palette"), "theme")
    var keys = Schema.rows([], [], ":toggles", "", null)[1]
    compare(keys.ipc.join("|"), "appsearch|openWith|? ")
    compare(Schema.rows([], [], ":toggles", "", null)[3].bin.join(" "), "qs-wallpaper-picker --themes")
  }

  // a label several hits share shows its module's name; a label of its own stays as it is
  function test_titles() {
    var modules = [mod("pentesting/proxychains", [{ key: "enable", label: "Enabled" }]),
      mod("pentesting/zaproxy", [{ key: "enable", label: "Enabled" }, { key: "port", label: "Proxy port", type: "int" }])]
    var hits = Schema.rows(modules, [], "", "proxy", null).filter(function (r) { return r.kind === "option" })
    // each hit sits under its module's header: a label two modules share keeps its own text
    compare(hits.map(function (r) { return r.title || "-" }).join(","), "-,-,-")
    compare(Schema.rows(modules, [], "pentesting/zaproxy", "", null)[0].title, undefined)
  }
}

'#

export const CONFIRM_ARM_TEST = r#'
import QtQuick
import QtTest

TestCase {
  name: "confirm-arm"

  ConfirmArm { id: arm }
  SignalSpy { id: confirmedSpy; target: arm; signalName: "confirmed" }

  function key(code, autoRepeat) { return { key: code, isAutoRepeat: autoRepeat, accepted: false } }

  function init() { arm.disarm(); confirmedSpy.clear() }

  function test_key_arms_then_confirms() {
    arm.press(true)
    verify(arm.armed)
    compare(confirmedSpy.count, 0)
    arm.press(true)
    verify(!arm.armed)
    compare(confirmedSpy.count, 1)
  }

  function test_y_confirms_n_keeps() {
    arm.press(true)
    var y = key(Qt.Key_Y, false)
    arm.answer(y)
    verify(y.accepted)
    compare(confirmedSpy.count, 1)
    arm.press(true)
    var n = key(Qt.Key_Escape, false)
    arm.answer(n)
    verify(n.accepted && !arm.armed)
    compare(confirmedSpy.count, 1)
  }

  function test_autorepeat_never_confirms() {
    arm.press(true)
    var held = key(Qt.Key_Y, true)
    arm.answer(held)
    verify(held.accepted && arm.armed)
    compare(confirmedSpy.count, 0)
  }

  // a navigation key disarms and passes on, so the panel still moves
  function test_other_key_disarms_and_passes() {
    arm.press(true)
    var down = key(Qt.Key_Down, false)
    arm.answer(down)
    verify(!down.accepted && !arm.armed)
  }

  // a click right after the arming one is the same press held or double-clicked
  function test_double_click_does_not_confirm() {
    arm.press(false)
    arm.press(false)
    verify(arm.armed)
    compare(confirmedSpy.count, 0)
    arm.armedAtMs -= arm.clickDelayMs
    arm.press(false)
    compare(confirmedSpy.count, 1)
  }

  function test_enter_confirms_its_target() {
    arm.press(true, "forget")
    var enter = key(Qt.Key_Return, false)
    arm.answer(enter)
    verify(enter.accepted)
    compare(confirmedSpy.count, 1)
    compare(confirmedSpy.signalArguments[0][0], "forget")
    verify(!arm.armed && arm.target === undefined)
  }

  // a press on another target arms that one instead of confirming the first
  function test_other_target_rearms() {
    arm.press(true, 1)
    arm.press(true, 2)
    verify(arm.armed)
    compare(arm.target, 2)
    compare(confirmedSpy.count, 0)
  }

  // CTRL or SHIFT alone is the start of a chord: the arm stays, the key passes on
  function test_modifier_keeps_armed() {
    arm.press(true)
    var ctrl = key(Qt.Key_Control, false)
    arm.answer(ctrl)
    verify(!ctrl.accepted && arm.armed)
  }

  function test_unarmed_answer_ignores() {
    var y = key(Qt.Key_Y, false)
    arm.answer(y)
    verify(!y.accepted)
    compare(confirmedSpy.count, 0)
  }
}
'#
