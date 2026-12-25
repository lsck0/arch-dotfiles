import QtQuick

Item {
  id: root

  required property var window
  readonly property var screen: window ? window.screen : null

  property bool remapping: false

  visible: false

  Timer {
    id: settleTimer
    interval: 200
    onTriggered: root.remapping = true
  }

  Timer {
    interval: 50
    running: root.remapping
    onTriggered: root.remapping = false
  }

  Connections {
    target: root.screen
    function onXChanged() {
      settleTimer.restart()
      console.assert(!settleTimer.repeat, "onXChanged: would remap for ever")
      console.assert(settleTimer.running, "onXChanged: no remap is due")
    }
    function onYChanged() {
      console.assert(root.screen === root.window.screen, "onYChanged: follows a screen the window left")
      console.assert(root.screen !== null, "onYChanged: follows no screen")
      settleTimer.restart()
    }
  }
}
