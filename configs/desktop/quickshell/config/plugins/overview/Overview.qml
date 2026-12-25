pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Ui

Item {
  id: root

  property bool opened: false

  readonly property int maxColumns: 4
  readonly property int maxTileWidth: Style.space(360)
  readonly property real screenShare: 0.9

  function workspacesAll() {
    const listed = Hyprland.workspaces.values.filter(w => w.id > 0 && w.monitor).sort((a, b) => a.id - b.id)
    console.assert(listed.every(w => !!w.monitor), "workspacesAll: a workspace without its monitor", listed.length)
    console.assert(listed.every((w, i) => i === 0 || w.id >= listed[i - 1].id), "workspacesAll: the workspaces are out of order", listed.length)
    return listed
  }

  function screenFor(monitor) {
    console.assert(!monitor || monitor.name !== "", "screenFor: a monitor without its name")
    return Util.screenNamed(monitor ? monitor.name : "")
  }

  property var workspaces: []
  Binding { target: root; property: "workspaces"; value: root.workspacesAll(); when: root.opened; restoreMode: Binding.RestoreNone }
  property int selectedIndex: 0
  // a workspace closed while open shrinks the list under the selection
  onWorkspacesChanged: root.selectedIndex = Math.max(0, Math.min(root.workspaces.length - 1, root.selectedIndex))
  readonly property bool multiMonitor: Quickshell.screens.length > 1

  function open() {
    Hyprland.refreshToplevels()
    panel.screen = Util.focusedScreen()
    var list = root.workspacesAll()
    var active = Hyprland.focusedWorkspace ? Hyprland.focusedWorkspace.id : -1
    root.selectedIndex = Math.max(0, list.findIndex(function (w) { return w.id === active }))
    pointerGate.reset()
    root.opened = true
    Qt.callLater(panel.focusKeys)
    Hyprland.dispatch("hl.dsp.submap(\"overview\")")
    console.assert(root.selectedIndex < Math.max(1, list.length), "open: past the last workspace", root.selectedIndex)
    console.assert(root.pendingWorkspace === "" || switchDelay.running, "open: an earlier pick never opened", root.pendingWorkspace)
    console.assert(root.selectedIndex === 0 || list[root.selectedIndex].id === active,
      "open: the cursor is not on the workspace in front", root.selectedIndex)
  }

  function close() {
    if (!root.opened) return
    root.opened = false
    Hyprland.dispatch("hl.dsp.submap(\"reset\")")
  }

  function move(delta) {
    console.assert(Math.abs(delta) <= root.maxColumns, "move: further than one row", delta)
    const before = root.selectedIndex
    pointerGate.reset()
    root.selectedIndex = Math.max(0, Math.min(root.workspaces.length - 1, root.selectedIndex + delta))
    console.assert(root.selectedIndex >= 0, "move: before the first workspace", root.selectedIndex)
    console.assert(root.selectedIndex < Math.max(1, root.workspaces.length), "move: past the last workspace", root.selectedIndex)
    console.assert(Math.abs(root.selectedIndex - before) <= Math.abs(delta), "move: the cursor jumped", root.selectedIndex)
  }

  function cycle(delta) {
    console.assert(Math.abs(delta) === 1, "cycle: more than one workspace a key", delta)
    const before = root.selectedIndex
    var n = root.workspaces.length
    pointerGate.reset()
    if (n > 0) root.selectedIndex = ((root.selectedIndex + delta) % n + n) % n
    console.assert(root.selectedIndex >= 0, "cycle: before the first workspace", root.selectedIndex)
    console.assert(root.selectedIndex < Math.max(1, n), "cycle: past the last workspace", root.selectedIndex)
    console.assert(n < 2 || root.selectedIndex !== before, "cycle: the key moved nothing", before)
  }

  function commit() {
    var workspace = root.workspaces[root.selectedIndex]
    console.assert(!!workspace || root.workspaces.length === 0, "commit: the cursor is on no workspace", root.selectedIndex)
    console.assert(!workspace || workspace.id > 0, "commit: a special workspace is picked", workspace && workspace.id)
    if (workspace) root.focusAndClose(workspace.id)
  }

  property string pendingWorkspace: ""

  function focusAndClose(id) {
    console.assert(Number.isInteger(id), "focusAndClose: the workspace id is no integer", id)
    console.assert(id > 0, "focusAndClose: a special workspace is picked", id)
    root.pendingWorkspace = String(id)
    root.close()
    switchDelay.restart()
    console.assert(!root.opened, "focusAndClose: the overview's keys stay bound over the workspace", id)
    console.assert(root.pendingWorkspace === String(id), "focusAndClose: closing lost the picked workspace", root.pendingWorkspace)
    console.assert(switchDelay.running, "focusAndClose: the picked workspace never opens", id)
  }

  Timer {
    id: switchDelay
    // the overview has closed before the workspace slides
    interval: Style.motion.exit

    onTriggered: {
      if (root.pendingWorkspace !== "") Hyprland.dispatch("hl.dsp.focus({ workspace = \"" + root.pendingWorkspace + "\" })")
      root.pendingWorkspace = ""
    }
  }

  PointerMoveGate {
    id: pointerGate
    referenceItem: panel.card
  }

  IpcHandler {
    target: "overview"
    function open(): string {
      root.open()
      console.assert(root.opened, "open: the caller hears ok for a closed overview")
      return "ok"
    }
    function close(): string {
      root.close()
      console.assert(!root.opened, "close: the caller hears ok for an open overview")
      return "ok"
    }
    function next(): string {
      if (root.opened) root.cycle(1); else root.open()
      console.assert(root.opened, "next: next left the overview closed")
      return "ok"
    }
    function prev(): string {
      if (root.opened) root.cycle(-1); else root.open()
      console.assert(root.opened, "prev: prev left the overview closed")
      return "ok"
    }
    function commit(): string {
      if (root.opened) root.commit()
      console.assert(!root.opened || root.workspaces.length === 0, "commit: the picked workspace left the overview open", root.selectedIndex)
      return "ok"
    }
  }

  OverlayCard {
    id: panel

    readonly property int columns: Math.min(root.maxColumns, Math.max(1, root.workspaces.length))
    readonly property int rowCount: Math.ceil(Math.max(1, root.workspaces.length) / columns)

    readonly property real aspectMax: {
      var out = 0

      for (let i = 0; i < root.workspaces.length; i++) {
        let s = root.screenFor(root.workspaces[i].monitor)
        if (s) out = Math.max(out, s.height / Math.max(1, s.width))
      }

      return out > 0 ? out : 9 / 16
    }

    readonly property real tileWidth: {
      var budgetW = (width * root.screenShare - chromeWidth - Style.spacing.xl * 2 - grid.spacing * (columns - 1)) / columns
      var budgetH = (height * root.screenShare - chromeHeight - Style.spacing.xl * 2 - grid.spacing * (rowCount - 1)) / rowCount
      return Math.max(Style.space(120), Math.min(root.maxTileWidth, budgetW, budgetH / aspectMax))
    }

    open: root.opened
    name: "overview"
    title: "workspaces"
    suffix: "[" + String(root.workspaces.length) + "]"
    hints: [["TAB/</>/^/v", "select"], ["ENTER", "go"], ["1-0", "direct"], ["ESC", "close"]]
    cardWidth: grid.implicitWidth + Style.spacing.xl * 2 + chromeWidth
    cardHeight: grid.implicitHeight + Style.spacing.xl * 2 + chromeHeight
    onDismissed: root.close()

    onKeyPressed: function (event) {
      if (event.key === Qt.Key_Escape) root.close()
      else if (event.key === Qt.Key_Left) root.move(-1)
      else if (event.key === Qt.Key_Right) root.move(1)
      else if (event.key === Qt.Key_Up) root.move(-panel.columns)
      else if (event.key === Qt.Key_Down) root.move(panel.columns)
      else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.commit()
      else if (event.key === Qt.Key_Tab) root.cycle(1)
      else if (event.key === Qt.Key_Backtab) root.cycle(-1)
      else if (event.key >= Qt.Key_1 && event.key <= Qt.Key_9) root.focusAndClose(event.key - Qt.Key_0)
      else if (event.key === Qt.Key_0) root.focusAndClose(10)
      else return
      event.accepted = true
    }

    Grid {
      id: grid
      anchors.centerIn: parent
      columns: panel.columns
      spacing: Style.spacing.lg
      verticalItemAlignment: Grid.AlignVCenter

      Repeater {
        model: root.workspaces

        BorderSurface {
          id: tile
          required property var modelData
          required property int index
          readonly property var toplevels: modelData.toplevels.values
          readonly property var output: root.screenFor(modelData.monitor)
          readonly property real outX: output ? output.x : 0
          readonly property real outY: output ? output.y : 0
          readonly property real outW: Math.max(1, output ? output.width : panel.width)
          readonly property real outH: Math.max(1, output ? output.height : panel.height)
          readonly property bool selected: index === root.selectedIndex
          readonly property real k: width / outW

          width: panel.tileWidth
          height: Math.round(panel.tileWidth * outH / outW)
          opacity: panel.boot.rowOpacity(index)
          color: Colors.panelFill
          // a resting tile is its dimmed preview alone; the border marks the selection
          borderSpec: selected ? Border.controlSpec("selected", Colors.menu.text, Colors.accent) : Border.none()
          clip: true

          Repeater {
            model: tile.toplevels

            Item {
              id: win
              required property var modelData
              readonly property var ipc: modelData.lastIpcObject || ({})
              readonly property var at: ipc.at || [tile.outX, tile.outY]
              readonly property var size: ipc.size || [tile.outW, tile.outH]

              x: (at[0] - tile.outX) * tile.k
              y: (at[1] - tile.outY) * tile.k
              width: Math.max(1, size[0] * tile.k)
              height: Math.max(1, size[1] * tile.k)
              z: ipc.fullscreen ? 2 : ipc.floating ? 1 : 0

              Rectangle {
                anchors.fill: parent
                color: Colors.surface
                border.width: Style.surface.borderWidth
                border.color: Util.alpha(Colors.foreground, Style.surface.edgeAlpha)
              }

              ScreencopyView {
                id: capture
                anchors.fill: parent
                captureSource: root.opened && win.modelData.wayland ? win.modelData.wayland : null
                live: root.opened && tile.selected
                paintCursor: false
              }

              Label {
                visible: !capture.hasContent
                anchors.centerIn: parent
                width: parent.width - Style.spacing.xs * 2
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                text: win.modelData.wayland ? String(win.modelData.wayland.appId || "--") : "--"
                dim: true
                caption: true
              }
            }
          }

          Label {
            visible: tile.toplevels.length === 0
            anchors.centerIn: parent
            text: "--"
            dim: true
          }

          Rectangle {
            anchors.fill: parent
            z: 3
            color: Util.alpha(Colors.background, tile.selected ? 0 : Style.translucency.scrim)
            Behavior on color { ColorAnimation { duration: Style.motion.fast; easing.type: Style.motion.fastEasing } }
          }

          Rectangle {
            z: 4
            anchors.left: parent.left
            anchors.top: parent.top
            width: label.implicitWidth + Style.spacing.sm * 2
            height: label.implicitHeight + Style.spacing.xs * 2
            color: Colors.panelFill

            Label {
              id: label
              anchors.centerIn: parent
              text: "[" + (tile.modelData.id === 10 ? "0" : String(tile.modelData.id)) + "]"
                + (root.multiMonitor ? " " + String(tile.modelData.monitor.name) : "")
                + (tile.modelData.active ? " *" : "") + (tile.toplevels.length > 0 ? " " + tile.toplevels.length : "")
              color: tile.selected ? Colors.menu.selectedText : tile.modelData.focused ? Colors.accentText : Colors.menu.text
              caption: true
              font.letterSpacing: Style.headerTracking
            }
          }

          HudFrame { shown: tile.selected; z: 5 }

          MouseArea {
            anchors.fill: parent
            z: 6
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onPositionChanged: function (mouse) {
              if (pointerGate.moved(tile, mouse)) root.selectedIndex = tile.index
            }
            onClicked: root.focusAndClose(tile.modelData.id)
          }
        }
      }
    }
  }
}
