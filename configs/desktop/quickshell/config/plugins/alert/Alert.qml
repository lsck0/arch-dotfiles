pragma ComponentBehavior: Bound
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Ui

Item {
  id: root

  property var shell: null

  // a model, not an array: an added or dismissed card animates alone, the others shift
  ListModel { id: alerts }

  // a refused payload returns why, for the summon's answer
  function open(payload) {
    payload = payload || {}
    if (!payload.title && !payload.body) return "alert needs a title or body"
    // an alert during the close replaces the closing card: the model never empties, so the window stays mapped
    var stale = root.closing ? alerts.count : 0
    closeTimer.stop()
    root.closing = false

    alerts.append({
      title: String(payload.title || "Reminder"),
      body: String(payload.body || ""),
      glyph: String(payload.glyph || "\u{f0020}"), // md-alarm
      kind: String(payload.kind || ""),
      message: String(payload.message || ""),
      at: Qt.formatTime(new Date(), Util.timeFormat),
      uid: root.nextUid++
    })
    if (stale > 0) root.removeCards(0, stale)
    console.assert(alerts.count > 0, "open: the new card is gone with the stale ones", alerts.count)
    console.assert(alerts.get(alerts.count - 1).uid === root.nextUid - 1, "open: the newest card is not the last", root.nextUid)
    console.assert(stale === 0 || alerts.count === 1, "open: a closing card outlives the new one", alerts.count)
    console.assert(alerts.count <= root.nextUid, "open: more cards than numbers given", alerts.count)
    console.assert(!closeTimer.running, "open: a pending close takes the new card")
  }

  // the window keeps its height until removed cards have slid out and the rest moved up
  property real heldHeight: 0
  Timer { id: release; interval: Style.motion.base; onTriggered: root.heldHeight = 0 }

  function removeCards(index, count) {
    console.assert(index >= 0, "removeCards: a card before the first", index)
    console.assert(count > 0, "removeCards: no card to remove", count)
    console.assert(index + count <= alerts.count, "removeCards: cards past the last", index + count)
    const kept = alerts.count - count
    root.heldHeight = Math.max(root.heldHeight, stack.contentHeight)
    release.restart()
    alerts.remove(index, count)
    console.assert(alerts.count === kept, "removeCards: other cards went too", alerts.count)
    console.assert(root.heldHeight > 0, "removeCards: the window shrinks before the cards slide out", root.heldHeight)
    console.assert(release.running, "removeCards: the window keeps the removed cards' height")
  }

  // the last card fades out with the stack, so the window stays until the fade ends
  function dismissAt(index) {
    if (root.closing || index < 0 || index >= alerts.count) return
    if (alerts.count === 1) root.close()
    else root.removeCards(index, 1)
    console.assert(!root.closing || alerts.count === 1, "dismissAt: the stack closes with alerts still unread", alerts.count)
  }

  // the card a snooze dismisses, by uid: cards dismissed meanwhile shift the indexes
  property int nextUid: 0
  property int snoozingUid: -1

  // the card goes only once reminder.nu has set the new reminder; a failure keeps it, reminder.nu notifies why
  function snoozeAt(index, minutes) {
    if (snoozeProc.running || !(minutes > 0) || index < 0 || index >= alerts.count) return false
    var alert = alerts.get(index)
    console.assert(alert.uid < root.nextUid, "snoozeAt: a card open() never numbered", alert.uid)
    var argv = [Paths.script("reminder.nu"), String(Math.floor(minutes))]
    // end of flags: a message such as "--call mom" stays the message
    if (alert.message) argv.push("--", alert.message)
    console.assert(argv.length === 2 || argv[2] === "--", "snoozeAt: the message can read as a flag", argv.length)
    console.assert(Number(argv[1]) > 0, "snoozeAt: a snooze of no time", minutes)
    root.snoozingUid = alert.uid
    snoozeProc.command = argv
    snoozeProc.running = true

    return true
  }

  Process {
    id: snoozeProc
    onExited: function(exitCode) {
      var uid = root.snoozingUid
      root.snoozingUid = -1
      if (exitCode !== 0) return
      for (let i = 0; i < alerts.count; i++) {
        if (alerts.get(i).uid === uid) return root.dismissAt(i)
      }
    }
  }

  readonly property int snoozeShortMin: 5
  readonly property int snoozeLongMin: 15

  // the keys and IPC act on the newest card, so one Esc after a burst drops one alert, not all of them
  function snoozeNewest(minutes) {
    console.assert(root.snoozeShortMin < root.snoozeLongMin, "snoozeNewest: the long snooze is the shorter one", root.snoozeLongMin)
    var last = alerts.count - 1
    if (last < 0 || alerts.get(last).kind !== "reminder") return false
    return root.snoozeAt(last, minutes)
  }

  function dismissNewest() {
    if (alerts.count === 0 || root.closing) return false
    console.assert(alerts.get(alerts.count - 1).uid >= alerts.get(0).uid, "dismissNewest: the last card is not the newest", alerts.count)
    const before = alerts.count
    root.dismissAt(alerts.count - 1)
    console.assert(before - alerts.count <= 1, "dismissNewest: one key dropped more than one alert", alerts.count)
    return true
  }

  IpcHandler {
    target: "alert"
    function dismiss(): string { return root.dismissNewest() ? "ok" : "none" }
    function snooze(minutes: int): string { return root.snoozeNewest(minutes) ? "ok" : "none" }
  }

  readonly property var mainScreen: Util.screenNamed(root.shell ? root.shell.mainScreenName : "") || Quickshell.screens[0] || null

  property bool closing: false

  function close() {
    root.closing = true
    closeTimer.restart()
    console.assert(closeTimer.running, "close: the cards fade out and never go", closeTimer.interval)
  }

  Timer {
    id: closeTimer
    interval: Style.motion.exit

    onTriggered: {
      alerts.clear()
      root.closing = false
    }
  }

  PanelWindow {
    id: win
    visible: alerts.count > 0
    screen: root.mainScreen
    // top centre: the top right corner is the toast column's
    anchors { top: true }
    margins { top: Style.bar.sizeHorizontal + Style.gapsOut } // qmllint disable missing-property
    implicitWidth: Style.space(440)
    implicitHeight: Math.min(Math.max(stack.contentHeight, root.heldHeight),
      (screen ? screen.height : stack.contentHeight) - Style.bar.sizeHorizontal - Style.gapsOut * 2) // qmllint disable missing-property
    color: "transparent"
    WlrLayershell.namespace: "quickshell-alert"
    WlrLayershell.layer: WlrLayer.Overlay
    // an on-demand layer takes the keyboard as it maps: an alert would swallow what is being typed, and a typed 5 or 1
    // would snooze it. Its keys work from a click in it until the pointer leaves
    property bool clicked: false
    WlrLayershell.keyboardFocus: clicked ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
    onVisibleChanged: if (!visible) clicked = false
    exclusionMode: ExclusionMode.Ignore

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent

      HoverHandler { onHoveredChanged: if (!hovered) win.clicked = false }
      // passive, so the cards' buttons still get the press
      PointHandler { onActiveChanged: if (active) win.clicked = true }

      onCloseRequested: root.dismissNewest()
      onTextKey: function(text) {
        if (text === "5") root.snoozeNewest(root.snoozeShortMin)
        else if (text === "1") root.snoozeNewest(root.snoozeLongMin)
      }

      // a burst of alerts (after a suspend) outgrows the screen, so the stack scrolls below the bar
      ToastList {
        id: stack
        anchors.fill: parent
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        spacing: Style.spacing.sm
        model: alerts
        opacity: root.closing ? 0 : 1

        delegate: GlassCard {
          id: card
          required property int index
          required property string title
          required property string body
          required property string glyph
          required property string kind
          required property string at
          // the keys act on the newest card, so only it shows them
          readonly property bool newest: index === alerts.count - 1

          width: stack.width
          readonly property real inset: shape.strokeWidth + Style.surface.padding
          implicitHeight: inner.implicitHeight + inset * 2
          // an alert asks for an answer: its edge is the accent
          strokeColor: Colors.accent

          Column {
            id: inner
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.topMargin: card.inset
            anchors.leftMargin: card.inset
            anchors.rightMargin: card.inset
            spacing: Style.spacing.md

            HudTitle {
              width: parent.width
              text: card.kind || "alert"
              suffix: ":: " + card.at
              size: Style.font.title
              blinking: win.visible
            }

            Item {
              width: parent.width
              height: Math.max(badge.height, texts.implicitHeight)

              Rectangle {
                id: badge
                width: Style.space(48)
                height: width
                color: Style.selectedFillFor(Colors.menu.text, Colors.accent)
                Label {
                  anchors.centerIn: parent
                  text: card.glyph
                  color: Colors.accentText
                  icon: true
                  font.pixelSize: Style.font.display
                  layer.enabled: Style.fx.glow > 0
                  layer.effect: Glow {}
                }
              }

              Column {
                id: texts
                anchors.left: badge.right
                anchors.leftMargin: Style.spacing.md
                anchors.right: parent.right
                anchors.verticalCenter: badge.verticalCenter
                spacing: Style.spacing.xxs

                Label {
                  width: parent.width
                  text: card.title
                  color: Colors.menu.text
                  font.pixelSize: Style.font.heading
                  font.bold: true
                  wrapMode: Text.WordWrap
                }
                Label {
                  width: parent.width
                  visible: card.body !== ""
                  text: card.body
                  color: Colors.menu.text
                  wrapMode: Text.WordWrap
                }
              }
            }

            Item {
              width: parent.width
              height: Math.max(actions.height, keyHints.visible ? keyHints.implicitHeight : 0)

              KeyHints {
                id: keyHints
                anchors.left: parent.left
                anchors.right: actions.left
                anchors.rightMargin: Style.spacing.md
                anchors.verticalCenter: parent.verticalCenter
                visible: card.newest && keyCatcher.activeFocus
                hints: (card.kind === "reminder" ? [["5", "snooze"], ["1", "long snooze"]] : []).concat([["ESC", "dismiss"]])
              }

              Row {
                id: actions
                anchors.right: parent.right
                spacing: Style.spacing.sm

                Repeater {
                  model: card.kind === "reminder" ? [root.snoozeShortMin, root.snoozeLongMin] : []

                  Button {
                    required property int modelData
                    variant: "chip"
                    text: "Snooze"
                    suffix: modelData + "m"
                    onClicked: root.snoozeAt(card.index, modelData)
                  }
                }
                Button {
                  variant: "chip"
                  text: "Dismiss"
                  selected: true
                  onClicked: root.dismissAt(card.index)
                }
              }
            }
          }
        }
      }
    }
  }
}
