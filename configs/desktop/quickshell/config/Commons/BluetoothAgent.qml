pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Bluetooth
import Quickshell.Io

// the shell's one BlueZ pairing agent (scripts/bluetooth-agent.py); a request with no panel open opens the main bar's
Singleton {
  id: root

  property var request: null
  // network panels showing the request; none open: the request opens the main bar's
  property int viewers: 0
  readonly property bool running: agentProc.running

  // a display request only shows the code: nothing to answer, it ends with the pairing or a cancel
  readonly property bool needsAnswer: !!request && request.type.indexOf("display-") !== 0

  function respond(accept, value) {
    console.assert(typeof accept === "boolean", "respond: accept is no boolean but", accept)
    if (!request) return
    console.assert(!needsAnswer || request.id !== undefined,
      "respond: a request without an id wants an answer", request.type)
    if (needsAnswer) agentProc.write(JSON.stringify({ id: request.id, accept: accept, value: value || "" }) + "\n")
    request = null
    console.assert(!root.needsAnswer, "respond: an answered request still wants an answer")
  }

  // a passkey or PIN shown for typing on the device stays until its pairing ends; bluez sends no message for that
  readonly property var requestDevice: request && !needsAnswer
    ? Bluetooth.devices.values.find(d => d.dbusPath === request.device) || null // qmllint disable missing-property
    : null

  Connections {
    target: root.requestDevice
    ignoreUnknownSignals: true
    function onPairingChanged() {
      console.assert(!root.needsAnswer, "onPairingChanged: watches the device of a request that wants an answer")
      if (!root.requestDevice.pairing) root.request = null
    }
    function onPairedChanged() {
      console.assert(!root.needsAnswer, "onPairedChanged: watches the device of a request that wants an answer")
      console.assert(root.request !== null, "onPairedChanged: a device is watched without a request")
      root.request = null
    }
  }

  // the agent runs while bluetoothd has an adapter; without one RegisterAgent fails and it retries on the next one
  readonly property bool wanted: !!Bluetooth.defaultAdapter // qmllint disable unresolved-type

  Process {
    id: agentProc
    running: root.wanted
    command: ["setpriv", "--pdeathsig", "TERM", Paths.script("bluetooth-agent.py")]
    stdinEnabled: true
    stdout: SplitParser {
      onRead: function(line) {
        if (!line) return
        var msg
        try { msg = JSON.parse(line) } catch (e) {
          console.warn("BluetoothAgent: not json:", line)
          return
        }
        if (!Util.isPlainObject(msg) || typeof msg.type !== "string") {
          console.warn("BluetoothAgent: no message type:", line)
          return
        }
        if (msg.type === "ready") return
        if (msg.type === "cancel") { root.request = null; return }
        root.request = msg
        if (root.viewers === 0) Quickshell.execDetached(Paths.ipcCall("bar", "open", "network"))
      }
    }

    onExited: {
      root.request = null
      if (root.wanted) restart.restart()
    }
  }

  // bluetoothd restarting, or the adapter coming up after the agent tried: try again. A plain `running = true` would
  // drop the binding, and an agent gone with bluetoothd would then stay down when the adapter returns
  Timer {
    id: restart
    interval: 5000
    onTriggered: if (root.wanted && !agentProc.running) agentProc.running = Qt.binding(() => root.wanted)
  }
}
