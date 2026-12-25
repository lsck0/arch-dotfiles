import QtQuick
import Quickshell
import qs.Commons

Item {
  id: root

  property var bar: null
  property string moduleName: ""
  property var settings: ({})
  // a bar too narrow for every widget drops the lowest first, across all three sections
  property int barPriority: 0
  // set by BarSection while the widget is dropped for width: it stays visible but takes no space
  property bool dropped: false

  implicitHeight: Style.bar.sizeHorizontal

  function closePanel() {
    console.assert(moduleName !== "", "closePanel: a widget without its name")
    if (bar) bar.closePanel(moduleName)
  }

  // leaves the widget's panel for one of the shell's own: `shell summon <id> <json>`
  function summon(id, json) {
    console.assert(id.startsWith("panel."), "summon: no panel of the shell", id)
    console.assert(json.startsWith("{"), "summon: the payload is no json object", id, json)
    closePanel()
    console.assert(!bar || bar.activePanel !== moduleName, "summon: this widget's panel stays open under", id)
    Quickshell.execDetached(Paths.ipcCall("shell", "summon", id, json))
  }

  property bool panelPinOnClick: true
  readonly property bool panelPinnable: panelPinOnClick && bar !== null
    && bar.panelNames.indexOf(moduleName) !== -1

  Item {
    anchors.fill: parent
    z: 1000
    enabled: root.panelPinnable
    TapHandler {
      acceptedButtons: Qt.LeftButton
      onTapped: root.bar.panelClick(root.moduleName)
    }
  }

  property real barX: 0

  function refreshBarX() {
    barXSettle.restart()
    console.assert(!barXSettle.repeat, "refreshBarX: would read the place for ever", moduleName)
    console.assert(barXSettle.running, "refreshBarX: the move waits for no reading", moduleName)
  }

  Timer {
    id: barXSettle
    interval: 16
    repeat: false
    onTriggered: {
      if (!root.bar || !root.bar.contentItem) return
      root.barX = root.mapToItem(root.bar.contentItem, 0, 0).x
    }
  }

  onXChanged: refreshBarX()
  onWidthChanged: refreshBarX()

  Connections {
    target: root.bar
    enabled: root.bar !== null
    function onLayoutRevisionChanged() {
      console.assert(root.bar.layoutRevision > 0,
        "onLayoutRevisionChanged: a layout before the first", root.bar.layoutRevision)
      root.refreshBarX()
    }
    function onWidthChanged() {
      console.assert(root.bar.width >= 0, "onWidthChanged: the bar is less than nothing wide", root.bar.width)
      console.assert(root.bar.contentItem !== undefined, "onWidthChanged: the bar is no window", root.moduleName)
      console.assert(root.bar !== root, "onWidthChanged: a widget that is its own bar", root.moduleName)
      root.refreshBarX()
    }
  }

  Component.onCompleted: refreshBarX()

  // a widget with a hover panel: entering opens it, leaving starts its close; hoverFill tints the trigger meanwhile
  property bool hoverPanel: false
  property bool hoverFill: false
  property int hoverCursor: Qt.PointingHandCursor
  readonly property bool hovered: hover.hovered

  Rectangle {
    anchors.fill: parent
    z: -1
    visible: root.hoverFill
    color: hover.hovered ? Style.hoverFill : "transparent"
    Behavior on color { ColorAnimation { duration: Style.motion.fast; easing.type: Style.motion.fastEasing } }
  }

  HoverHandler {
    id: hover
    enabled: root.hoverPanel || root.hoverFill
    cursorShape: root.hoverCursor
    onHoveredChanged: {
      if (!root.hoverPanel || !root.bar) return
      if (hovered) root.bar.hoverOpen(root.moduleName)
      else root.bar.hoverTriggerExit(root.moduleName)
    }
  }
}
