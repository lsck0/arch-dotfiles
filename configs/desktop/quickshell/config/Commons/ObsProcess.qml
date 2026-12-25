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
  property string errorText: ""
  // obs-status.nu's last line while connected, {} otherwise; every Obs bar widget draws from it
  property var status: ({})
  readonly property var outputFlags: ["streaming", "recording", "virtualcam", "replayBuffer"]

  // one line of obs-status.nu, also each Obs widget's cue to take its numbers
  signal statusRead(var payload)

  function statusApply(payload) {
    console.assert(Util.isPlainObject(payload), "statusApply: a status is an object, not", payload)
    console.assert(typeof payload.connected === "boolean",
      "statusApply: a status that does not say whether it is connected")
    root.errorText = String(payload.error || "")

    if (payload.connected !== true) {
      root.statusClear()
      root.statusRead(payload)
      return
    }

    if (!root.connected) Quickshell.execDetached([root.listenScript, "reconcile"])
    // any output that shows or keeps the screen: the censor and the idle inhibit follow it, not only live and rec;
    // outputActive before connected: the other order lifts the censor for a moment on every reconnect mid-stream
    root.outputActive = root.outputFlags.some(key => payload[key] === true)
    root.connected = true
    console.assert(root.outputActive === root.live,
      "statusApply: connected, yet what is live does not follow the outputs")
    root.inputMutes = (payload.mutes && typeof payload.mutes === "object") ? payload.mutes : ({})
    root.inputVolumes = (payload.volumes && typeof payload.volumes === "object") ? payload.volumes : ({})
    root.status = payload
    root.statusRead(payload)
  }

  function statusClear() {
    root.connected = false
    root.outputActive = false
    root.inputVolumes = ({})
    root.inputMutes = ({})
    root.status = ({})
    console.assert(!root.outputActive, "statusClear: cleared, yet an output counts as active")
    console.assert(!root.connected, "statusClear: cleared, yet connected")
  }

  function send(command) {
    console.assert(statusProc.stdinEnabled, "send: the helper takes no commands")
    console.assert(typeof command.cmd === "string", "send: a command without a name", command)
    console.assert(command.cmd !== "", "send: a command with an empty name")
    if (!statusProc.running) return
    statusProc.write(JSON.stringify(command) + "\n")
  }

  function setInputVolume(source, value) {
    console.assert(typeof source === "string", "setInputVolume: no source's name", source)
    console.assert(value >= 0, "setInputVolume: a volume below 0", source, value)
    console.assert(value <= 1, "setInputVolume: a volume above 1", source, value)
    root.inputVolumes = Util.mapSet(root.inputVolumes, source, value)
    console.assert(root.inputVolumes[source] === value,
      "setInputVolume: the fader's own copy missed the change", source)
    root.send({ "cmd": "setInputVolume", "source": source, "volume": value })
  }

  onRunningChanged: {
    if (root.running) return
    root.errorText = ""
    root.statusClear()
    root.statusRead({ connected: false })
  }

  function listenSet(on) {
    console.assert(typeof on === "boolean", "listenSet: on is no boolean but", on)
    console.assert(root.listenScript.startsWith("/"), "listenSet: the toggle's path is relative", root.listenScript)
    if (on !== root.listening) Quickshell.execDetached([root.listenScript, on ? "on" : "off"])
  }

  function probe() {
    if (!proc.running) proc.running = true
    console.assert(proc.command.length > 0, "probe: no command to probe with")
  }

  Component.onCompleted: root.probe()

  // one helper for every bar: it owns the websocket, the profile restore and the censor state
  Process {
    id: statusProc
    running: root.running
    onRunningChanged: if (!running && root.running) statusRestart.restart()
    stdinEnabled: true
    command: [Paths.barWidget("obs-status.nu")]

    stdout: SplitParser {
      onRead: function(line) {
        if (!line) return
        let payload
        try {
          payload = JSON.parse(line)
        } catch (e) {
          console.warn("obs-status: unparsable line:", line, e)
          return
        }
        root.statusApply(payload)
      }
    }

    stderr: SplitParser {
      onRead: function(line) {
        if (line) console.warn(line)
      }
    }
  }

  Timer {
    id: statusRestart
    interval: 2000
    onTriggered: statusProc.running = Qt.binding(() => root.running)
  }

  ToggleState {
    id: listenState
    script: "toggle-obs-listen.nu"
  }

  IpcHandler {
    function toggleListen(): string {
      console.assert(listenState.active, "toggleListen: the toggle's state is not read")
      console.assert(root.listenScript.length > 0, "toggleListen: no toggle to call")
      root.listenSet(!root.listening)
      return "ok"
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
    const shown = ToplevelManager.toplevels.values.some(t => /^(com\.obsproject\.Studio|obs)$/i.test(String(t.appId || "")))
    console.assert(!shown || ToplevelManager.toplevels.values.length > 0, "hasWindow: a window without any toplevel")
    return shown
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
