pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

Singleton {
  id: root
  property bool running: false
  property bool probed: false
  property bool connected: false
  property bool outputActive: false
  // what is on screen may be on the stream; fails closed while obs runs unreachable and before the first probe
  readonly property bool live: outputActive || ((running || !probed) && !connected)
  readonly property bool listening: listenState.state === "on"
  readonly property string listenScript: listenState.path
  property var inputVolumes: ({})
  property var inputMutes: ({})

  function listenSet(on) {
    if (on !== root.listening) Quickshell.execDetached([root.listenScript, on ? "on" : "off"])
  }

  function probe() {
    if (!proc.running) proc.running = true
  }

  Component.onCompleted: root.probe()

  ToggleState {
    id: listenState
    script: "toggle-obs-listen.nu"
  }

  IpcHandler {
    function toggleListen(): void {
      root.listenSet(!root.listening)
    }

    target: "obs"
  }

  Process {
    id: proc
    command: ["pgrep", "-x", "obs"]
    onExited: function(exitCode) {
      root.running = exitCode === 0
      root.probed = true
      if (root.running && !exitWait.running) exitWait.running = true
    }
  }

  // a closing obs drops its socket and its window well before its process is gone: the censor holds until it is
  Process {
    id: exitWait
    command: ["pidwait", "-x", "obs"]
    onExited: root.probe()
  }

  // an obs window coming up starts the probe; pidwait reports the exit, so nothing polls
  property bool windowed: false

  function hasWindow() {
    return ToplevelManager.toplevels.values.some(t => /^(com\.obsproject\.Studio|obs)$/i.test(String(t.appId || "")))
  }

  Connections {
    function onValuesChanged() {
      var shown = root.hasWindow()
      if (shown && !root.windowed && !root.running) root.probe()
      root.windowed = shown
    }

    target: ToplevelManager.toplevels
  }
}
