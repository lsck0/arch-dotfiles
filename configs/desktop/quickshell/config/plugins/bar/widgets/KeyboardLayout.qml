import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Ui
import qs.Commons
import "KeyboardLayoutModel.js" as KeyboardLayoutModel

BarWidget {
  id: root
  moduleName: "keyboard-layout"
  barPriority: 45

  property string layoutFull: ""
  property string keyboardName: ""
  property string typedKeyboardName: ""
  property bool multipleLayouts: true
  property var layoutBriefs: ({})
  // a lone layout shows no label, so its briefs are never listed
  property bool briefsAsked: false
  onVisibleChanged: if (visible && !briefsAsked) briefsAsked = briefsProc.running = true
  readonly property string layoutLabel: KeyboardLayoutModel.shortLabel(layoutFull, layoutBriefs)

  function cycleLayout() {
    if (!root.keyboardName) return
    console.assert(KeyboardLayoutModel.isTypedKeyboard(root.keyboardName),
      "cycleLayout: nobody types on", root.keyboardName)
    Quickshell.execDetached(["hyprctl", "switchxkblayout", root.keyboardName, "next"])
    refreshTimer.restart()
    console.assert(refreshTimer.running, "cycleLayout: the new layout is never read", root.keyboardName)
  }

  Component.onCompleted: queryProc.run()

  Connections {
    target: Hyprland

    function onRawEvent(event) {
      if (!event || !event.name) return
      var name = String(event.name)
      console.assert(!name.includes(">>"), "onRawEvent: the event's data is still on its name", name)
      console.assert(name !== "", "onRawEvent: an event without a name")

      if (name === "activelayout") {
        const named = KeyboardLayoutModel.eventKeyboardName(event)
        if (named) root.typedKeyboardName = named
      }

      if (name.indexOf("activelayout") !== -1 || name === "configreloaded") queryProc.run()
    }
  }

  JsonProcess {
    id: queryProc
    command: ["hyprctl", "-j", "devices"]
    // a refresh asked for while one runs follows it: JsonProcess.run queues it
    onRunningChanged: if (running) stallTimer.restart(); else stallTimer.stop()
    onParsed: function(devices) {
      const listed = devices ? devices.keyboards : null
      if (!Util.isList(listed)) return

      const typed = listed.filter(k => KeyboardLayoutModel.isTypedKeyboard(k.name))
      const kb = KeyboardLayoutModel.selectKeyboard(typed, root.typedKeyboardName)
      if (!kb || !kb.active_keymap) {
        if (typed.length === 0) {
          root.layoutFull = ""
          root.keyboardName = ""
        }
        return
      }

      root.keyboardName = String(kb.name || "")
      root.multipleLayouts = kb.layout === undefined || String(kb.layout).indexOf(",") !== -1
      root.layoutFull = kb.active_keymap
    }
  }

  Process {
    id: briefsProc
    command: ["xkbcli", "list", "--load-exotic"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.layoutBriefs = KeyboardLayoutModel.layoutBriefs(text)
    }
  }

  Timer {
    id: refreshTimer
    interval: 600
    onTriggered: queryProc.run()
  }

  Timer {
    id: stallTimer
    interval: 5000

    onTriggered: {
      queryProc.running = false
      refreshTimer.restart()
    }
  }

  visible: layoutLabel !== "" && multipleLayouts
  implicitWidth: button.implicitWidth

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.layoutLabel
    fontSize: Style.font.caption
    horizontalMargin: Style.spacing.xs
    hoverFill: true
    tooltipText: root.layoutFull
    onPressed: function() { root.cycleLayout() }
  }
}
