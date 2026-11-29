#!/usr/bin/env -S nu --no-config-file
# NotificationLogic.js under qmltestrunner: the toast's action filter, the sender name of a snapshot, the history list,
# the exec argv allowlist, the img tag stripping, the hyphen joiner, who passes dnd and which closed toast goes to
# history

use ../../scripts/lib/qml-test.nu [qml-test-run]

const LOGIC = path self NotificationLogic.js
const TEST = '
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
'

def main [] {
    qml-test-run $TEST {|dir| cp $LOGIC $dir }
}
