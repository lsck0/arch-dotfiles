pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell.Hyprland
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "workspaces"
  barPriority: 100

  // hyprland_keybindings.lua WORKSPACE_COUNT: workspaces 1 to 10 on the keys 1 to 0
  readonly property int workspaceCount: 10

  function workspaceById(id) {
    console.assert(Number.isInteger(id), "workspaceById: no workspace's id", id)
    console.assert(id <= root.workspaceCount, "workspaceById: a workspace the bar never shows", id)
    return Hyprland.workspaces.values.find(w => w.id === id) || null
  }

  function scrollWorkspace(direction) {
    console.assert(Math.abs(direction) === 1, "scrollWorkspace: goes one workspace back or on, not", direction)
    var ids = root.workspaceIds
    if (ids.length === 0) return
    var currentId = root.activeWorkspaceId !== -1 ? root.activeWorkspaceId : ids[0]
    var index = Math.max(0, ids.indexOf(currentId))
    console.assert(index < ids.length, "scrollWorkspace: a workspace past the last", index)
    root.focusWorkspace(ids[(index + direction + ids.length) % ids.length])
  }

  readonly property var myMonitor: root.bar && root.bar.modelData
    ? Hyprland.monitorFor(root.bar.modelData) : null

  readonly property int activeWorkspaceId: {
    if (root.myMonitor && root.myMonitor.activeWorkspace)
      return root.myMonitor.activeWorkspace.id
    return Hyprland.focusedWorkspace !== null ? Hyprland.focusedWorkspace.id : -1
  }

  // a string, so window churn that leaves the id list as it was does not rebuild the cells
  readonly property string workspaceKey: {
    const ids = Hyprland.workspaces.values.filter(w => w.id > 0 && w.id <= root.workspaceCount
      && (!root.myMonitor || w.monitor === root.myMonitor)
      && (w.toplevels.values.length > 0 || w.id === root.activeWorkspaceId)).map(w => w.id)
    return [...new Set(ids)].sort((left, right) => left - right).join(" ")
  }

  readonly property var workspaceIds: workspaceKey === "" ? [] : workspaceKey.split(" ").map(Number)

  function focusWorkspace(id) {
    console.assert(Number.isInteger(id), "focusWorkspace: no workspace's id", id)
    console.assert(id > 0, "focusWorkspace: a special workspace takes no focus", id)
    Hyprland.dispatch("hl.dsp.focus({ workspace = \"" + id + "\" })")
  }

  readonly property real trailingGap: Style.spaceReal(1.5)

  implicitWidth: grid.implicitWidth + trailingGap
  implicitHeight: grid.implicitHeight

  property real pillTargetX: 0
  property real pillX: 0
  property real pillRight: 0
  property bool pillShown: false
  property bool movingRight: true
  // a focused workspace without a cell (a named one, or past workspaceCount) takes the pill away; the next cell snaps it.
  // Checked once the bindings settle: the id changes before the cell list catches up with it.
  readonly property bool activeHasCell: workspaceIds.indexOf(activeWorkspaceId) !== -1
  function pillHideStray() {
    console.assert(!pillShown || pillTargetX >= 0, "pillHideStray: the pill lies outside the bar", pillTargetX)
    if (!activeHasCell) pillShown = false
    console.assert(activeHasCell || !pillShown, "pillHideStray: the pill marks no cell", activeWorkspaceId)
  }
  onActiveHasCellChanged: if (!activeHasCell) Qt.callLater(pillHideStray)

  // a hidden pill jumps to its cell: the behaviors animate only while it shows
  function placePill(x, w) {
    console.assert(x >= 0, "placePill: the pill lies outside the bar", x)
    console.assert(w >= 0, "placePill: a pill less than nothing wide", w)
    root.movingRight = x >= root.pillTargetX
    root.pillTargetX = x
    root.pillX = x
    root.pillRight = x + w
    root.pillShown = true
  }

  Behavior on pillX {
    enabled: root.pillShown

    NumberAnimation {
      duration: root.movingRight ? Style.motion.slow : Style.motion.fast
      easing.type: Easing.BezierSpline
      easing.bezierCurve: Style.motion.enter
    }
  }

  Behavior on pillRight {
    enabled: root.pillShown

    NumberAnimation {
      duration: root.movingRight ? Style.motion.fast : Style.motion.slow
      easing.type: Easing.BezierSpline
      easing.bezierCurve: Style.motion.enter
    }
  }

  BarPill {
    visible: root.pillShown
    bar: root.bar
    x: root.pillX
    width: Math.max(0, root.pillRight - root.pillX)
    height: parent.height
  }

  RowLayout {
    id: grid
    anchors.fill: parent
    anchors.rightMargin: root.trailingGap
    spacing: Style.space(1)

    Repeater {
      model: root.workspaceIds

      Item {
        id: cell
        required property int modelData

        readonly property var workspace: root.workspaceById(modelData)
        readonly property int windows: workspace !== null ? workspace.toplevels.values.length : 0
        readonly property bool occupied: windows > 0
        readonly property bool focused: root.activeWorkspaceId === modelData
        readonly property bool urgent: workspace !== null && workspace.urgent === true && !focused

        function report() {
          console.assert(cell.width >= 0, "report: a cell less than nothing wide", cell.width)
          console.assert(cell.modelData > 0, "report: a cell for a special workspace", cell.modelData)
          if (cell.focused) root.placePill(cell.x, cell.width)
        }
        onFocusedChanged: report()
        onXChanged: report()
        onWidthChanged: report()
        Component.onCompleted: report()

        implicitWidth: btn.implicitWidth
        implicitHeight: btn.implicitHeight

        WidgetButton {
          id: btn
          bar: root.bar
          // urgent carries a mark beside its colour
          text: String(cell.modelData % root.workspaceCount) + (cell.urgent ? "!" : "")
          active: cell.focused
          foreground: cell.urgent ? Colors.urgentText
            : cell.occupied ? Colors.bar.text : Colors.textDim
          hoverFill: !cell.focused
          fixedWidth: Style.bar.statusSlot
          onPressed: function() { root.focusWorkspace(cell.modelData) }
        }
      }
    }
  }

  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.NoButton
    readonly property int wheelNotchDelta: 120
    property int wheelAccumDelta: 0
    onWheel: function(event) {
      if (event.angleDelta.y === 0) return
      wheelAccumDelta += event.angleDelta.y
      while (wheelAccumDelta <= -wheelNotchDelta) {
        wheelAccumDelta += wheelNotchDelta
        root.scrollWorkspace(1)
      }
      while (wheelAccumDelta >= wheelNotchDelta) {
        wheelAccumDelta -= wheelNotchDelta
        root.scrollWorkspace(-1)
      }
    }
  }
}
