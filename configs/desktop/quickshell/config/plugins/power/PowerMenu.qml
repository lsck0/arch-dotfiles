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
  property int pendingIndex: -1
  // a confirm closer than this to the arming press is the same press held or double-clicked
  property double armedAt: 0
  readonly property int armDelay: 400
  readonly property var pendingAction: pendingIndex >= 0 ? actions[pendingIndex] : null

  function open() {
    root.selectedIndex = 0
    root.pendingIndex = -1
    pointerGate.reset()
    root.opened = true
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function close() {
    root.opened = false
    root.pendingIndex = -1
  }

  function toggle() { root.opened ? root.close() : root.open() }

  function activate(index) {
    var action = root.actions[index]
    if (!action) return

    if (action.confirm && root.pendingIndex !== index) {
      root.selectedIndex = index
      root.pendingIndex = index
      root.armedAt = Date.now()
      return
    }

    if (action.confirm && Date.now() - root.armedAt < root.armDelay) return
    Quickshell.execDetached(action.cmd)
    root.close()
  }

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
      ? [["Y/ENTER", root.pendingAction.label.toLowerCase()], ["N/ESC", "cancel"]]
      : [["</>", "select"], ["ENTER", "run"], [root.actions.map(function(action) { return action.hotkey }).join("/"), "direct"], ["ESC", "close"]]
    cardWidth: actionRow.implicitWidth + chromeWidth
    cardHeight: actionRow.implicitHeight + chromeHeight
    onDismissed: root.close()

    Item {
      id: keyCatcher
      anchors.fill: parent
      focus: true
      Keys.priority: Keys.BeforeItem
      Keys.onPressed: function(event) {
        if (root.pendingAction) {
          if (event.isAutoRepeat) {}
          else if (event.key === Qt.Key_Y || event.key === Qt.Key_Return || event.key === Qt.Key_Enter
              || root.hotkeyIndex(event.key) === root.pendingIndex)
            root.activate(root.pendingIndex)
          else if (event.key !== Qt.Key_Shift)
            root.pendingIndex = -1
          event.accepted = true
          return
        }
        if (event.key === Qt.Key_Escape) root.close()
        // arrows and tab only: a letter is always an action's hotkey (L is lock)
        else if (event.key === Qt.Key_Left || event.key === Qt.Key_Backtab) root.select(-1)
        else if (event.key === Qt.Key_Right || event.key === Qt.Key_Tab) root.select(1)
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.activate(root.selectedIndex)
        else {
          let index = root.hotkeyIndex(event.key)
          if (index < 0) return
          root.activate(index)
        }
        event.accepted = true
      }
    }

    Row {
      id: actionRow
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: parent.top
      spacing: Style.spacing.md

      Repeater {
        model: root.actions

        BorderSurface {
          id: tile
          required property var modelData
          required property int index
          opacity: panel.boot.rowOpacity(index)
          readonly property bool selected: index === root.selectedIndex
          readonly property bool pending: index === root.pendingIndex
          readonly property color tint: pending ? Colors.urgent : Colors.accent

          width: Style.space(132)
          height: Style.space(132)
          radius: Style.shape.data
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
              color: tile.selected ? tile.tint : Colors.menu.text
              icon: true
              font.pixelSize: Style.font.displayLarge
              layer.enabled: tile.selected && Style.fx.glow > 0
              layer.effect: Glow {}
            }

            Label {
              anchors.horizontalCenter: parent.horizontalCenter
              text: tile.modelData.label + (tile.pending ? " ?" : "")
              color: tile.pending ? Colors.urgentText : Colors.menu.text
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
