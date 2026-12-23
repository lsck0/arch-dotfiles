pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

Item {
  id: root

  property bool opened: false
  property int selectedIndex: 0
  readonly property string userName: Quickshell.env("USER") || Quickshell.env("LOGNAME") || ""
  readonly property var actions: [
    { label: "Lock", hotkey: "L", icon: "\u{f023}", cmd: ["loginctl", "lock-session"] },
    { label: "Exit", hotkey: "E", icon: "\u{f08b}", cmd: ["uwsm", "stop"], confirm: true },
    { label: "Suspend", hotkey: "Z", icon: "\u{f04b2}", cmd: ["systemctl", "suspend", "--check-inhibitors=no"] },
    { label: "Shutdown", hotkey: "S", icon: "\u{f011}", cmd: ["systemctl", "poweroff"], confirm: true },
    { label: "Reboot", hotkey: "R", icon: "\u{f0709}", cmd: ["systemctl", "reboot"], confirm: true },
    { label: "Firmware", hotkey: "F", icon: "\u{f0493}", cmd: ["systemctl", "reboot", "--firmware-setup"], confirm: true }
  ]
  readonly property int pendingIndex: arm.armed ? arm.target : -1
  readonly property var pendingAction: pendingIndex >= 0 ? actions[pendingIndex] : null

  function open() {
    root.selectedIndex = 0
    arm.disarm()
    pointerGate.reset()
    root.opened = true
    Qt.callLater(panel.focusKeys)
  }

  function close() {
    root.opened = false
    arm.disarm()
  }

  function toggle() { root.opened ? root.close() : root.open() }

  function activate(index, byKey) {
    var action = root.actions[index]
    if (!action) return

    if (!action.confirm) {
      root.run(action)
      return
    }

    root.selectedIndex = index
    arm.press(byKey, index)
  }

  function run(action) {
    Quickshell.execDetached(action.cmd)
    root.close()
  }

  ConfirmArm { id: arm; onConfirmed: function(index) { root.run(root.actions[index]) } }

  function hotkeyIndex(key) {
    var letter = String.fromCharCode(key).toUpperCase()
    return root.actions.findIndex(function(action) { return action.hotkey === letter })
  }

  function select(step) {
    pointerGate.reset()
    root.selectedIndex = Math.max(0, Math.min(root.actions.length - 1, root.selectedIndex + step))
  }

  PointerMoveGate {
    id: pointerGate
    referenceItem: panel.card
  }

  IpcHandler {
    target: "powermenu"
    function toggle(): string { root.toggle(); return "ok" }
    function open(): string { root.open(); return "ok" }
    function close(): string { root.close(); return "ok" }
  }

  OverlayCard {
    id: panel
    open: root.opened
    name: "powermenu"
    title: "power"
    suffix: root.userName.length > 0 ? "@" + root.userName : ""
    hints: root.pendingAction
      ? [["Y/ENTER", root.pendingAction.label.toLowerCase()], ["N/ESC", "keep"]]
      : [["</>", "select"], ["ENTER", "run"], [root.actions.map(function(action) { return action.hotkey }).join("/"), "direct"], ["ESC", "close"]]
    cardWidth: actionRow.implicitWidth + chromeWidth
    cardHeight: actionRow.implicitHeight + chromeHeight
    onDismissed: root.close()

    onKeyPressed: function(event) {
      // the armed action's own hotkey confirms it too, as Y/ENTER does
      if (root.pendingAction) {
        if (!event.isAutoRepeat && root.hotkeyIndex(event.key) === root.pendingIndex) arm.press(true, root.pendingIndex)
        else arm.answer(event)
        event.accepted = true
        return
      }
      if (event.key === Qt.Key_Escape) root.close()
      // arrows and tab only: a letter is always an action's hotkey (L is lock)
      else if (event.key === Qt.Key_Left || event.key === Qt.Key_Backtab) root.select(-1)
      else if (event.key === Qt.Key_Right || event.key === Qt.Key_Tab) root.select(1)
      else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.activate(root.selectedIndex, true)
      else {
        let index = root.hotkeyIndex(event.key)
        if (index < 0) return
        root.activate(index, true)
      }
      event.accepted = true
    }

    Grid {
      id: actionRow
      readonly property int tileSize: Style.space(132)
      readonly property real room: (panel.screen ? panel.screen.width : 0) - Style.gapsOut * 2 - panel.chromeWidth // qmllint disable missing-property

      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: parent.top
      spacing: Style.spacing.md
      // a vertical screen takes the tiles in rows
      columns: Math.max(1, Math.min(root.actions.length, Math.floor((room + spacing) / (tileSize + spacing))))

      Repeater {
        model: root.actions

        BorderSurface {
          id: tile
          required property var modelData
          required property int index
          opacity: panel.boot.rowOpacity(index)
          readonly property bool selected: index === root.selectedIndex
          readonly property bool pending: index === root.pendingIndex
          readonly property color tint: pending ? Colors.warn : Colors.accent
          readonly property color tintText: Colors.textOnFill(tint, Style.selectedFillFor(Colors.menu.text, tint))

          width: actionRow.tileSize
          height: actionRow.tileSize
          color: selected ? Style.selectedFillFor(Colors.menu.text, tint) : Style.normalFillFor(Colors.menu.text, tint)
          // a resting tile is its fill alone; the border marks the selection
          borderSpec: selected ? Border.controlSpec("selected", Colors.menu.text, tint) : Border.none()
          Behavior on color { ColorAnimation { duration: Style.motion.fast; easing.type: Style.motion.fastEasing } }

          Column {
            anchors.centerIn: parent
            spacing: Style.spacing.sm

            Label {
              anchors.horizontalCenter: parent.horizontalCenter
              text: tile.modelData.icon
              color: tile.selected ? tile.tintText : Colors.menu.text
              icon: true
              font.pixelSize: Style.font.displayLarge
              layer.enabled: tile.selected && Style.fx.glow > 0
              layer.effect: Glow {}
            }

            Label {
              anchors.horizontalCenter: parent.horizontalCenter
              text: tile.modelData.label + (tile.pending ? " ?" : "")
              color: tile.pending ? tile.tintText : Colors.menu.text
              font.capitalization: Font.AllUppercase
              font.letterSpacing: Style.headerTracking
            }
          }

          Label {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.topMargin: Style.spacing.sm
            anchors.leftMargin: Style.spacing.sm
            text: "[" + tile.modelData.hotkey + "]"
            color: tile.selected ? Colors.menu.text : Colors.textDim
            caption: true
            font.letterSpacing: Style.headerTracking
          }

          HudFrame { shown: tile.selected; color: tile.tint }

          MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onPositionChanged: function(mouse) {
              if (pointerGate.moved(tile, mouse) && !root.pendingAction) root.selectedIndex = tile.index
            }
            onClicked: root.activate(tile.index)
          }
        }
      }
    }
  }
}
