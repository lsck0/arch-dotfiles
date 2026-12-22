import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// record.nu's transient unit, reread on `toggles changed record.nu` from its start and its ExecStopPost; nothing polls
BarIndicator {
  id: root

  readonly property string unit: "screen-record.service"
  readonly property string script: "record.nu"
  readonly property string recordPath: Paths.dotfiles + "/configs/desktop/hyprland/scripts/" + script

  property string file: ""
  property real startedSec: 0
  property real nowSec: 0
  // a refresh asked for while a read runs, which may have seen the old state: read once more after it
  property bool again: false

  function refresh() {
    if (reader.running) again = true
    else reader.running = true
  }

  function apply(text) {
    var fields = {}

    for (const line of text.split("\n")) {
      const at = line.indexOf("=")
      if (at > 0) fields[line.slice(0, at)] = line.slice(at + 1)
    }

    // deactivating while ExecStopPost runs already counts as stopped
    active = fields.ActiveState === "active"
    file = active ? (fields.Description || "") : ""
    startedSec = Number(String(fields.ActiveEnterTimestamp || "").replace("@", "")) || 0
  }

  text: "\u{f044a}"
  foreground: Colors.capturingText
  tooltipText: "Stop recording" + (startedSec > 0 && nowSec > 0 ? " " + Util.clock(nowSec - startedSec) : "") + (file ? "\n" + file : "")

  // the bar shows the tooltip text as of the hover, so the elapsed time is taken then instead of ticking
  onEntered: {
    nowSec = Date.now() / 1000
    if (bar) bar.showTooltip(root, tooltipText)
  }

  onPressed: function() { Quickshell.execDetached(["uwsm-app", "-s", "b", "--", recordPath, "stop"]) }

  Component.onCompleted: refresh()

  Process {
    id: reader
    command: ["systemctl", "--user", "show", "--timestamp=unix", "-p", "ActiveState", "-p", "Description",
      "-p", "ActiveEnterTimestamp", root.unit]
    // the output can finish after the exit, so it applies on its own end
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.apply(text || "")
    }

    onExited: {
      if (root.again) {
        root.again = false
        reader.running = true
      }
    }
  }

  Connections {
    target: ToggleEvents
    function onChanged(script) { if (script === root.script) root.refresh() }
  }
}
