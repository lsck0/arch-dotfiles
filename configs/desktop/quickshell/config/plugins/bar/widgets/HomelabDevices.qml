pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// The Homelab panel's devices section: KDE Connect's reachable devices and this machine's Syncthing peers and folders
Column {
  id: root

  // asks the panel holding this to close, after an action that opens a window
  signal done()

  readonly property string service: "org.kde.kdeconnect"
  readonly property string devicesPath: "/modules/kdeconnect/devices"
  // connectivity_report's strength scale: 0 to 4 bars
  readonly property int signalBarsMax: 4

  // devices-status.nu's record: KDE Connect's devices phones first, and the Syncthing peers
  property var kdeconnect: []
  property var syncthing: ({ available: false, devices: [], folders: [] })
  property string statusError: ""

  // homelab-status.nu's devices: every lab device as the NAS and the router see it; without them this machine's peers
  property var labDevices: []
  // a wireguard handshake this recent counts as connected over the vpn
  readonly property int vpnRecentMin: 5

  readonly property var peers: syncthing.available ? syncthing.devices : []
  readonly property var folders: syncthing.available ? syncthing.folders : []
  readonly property bool fromLab: labDevices.length > 0
  readonly property int shownCount: fromLab ? labDevices.length : peers.length
  readonly property int onlineCount: (fromLab ? labDevices : peers).filter(function (d) { return d.connected }).length

  visible: kdeconnect.length > 0 || shownCount > 0 || folders.length > 0 || statusError !== ""
  spacing: Style.spacing.xs

  // the holding panel is open: syncthing has no session bus signal, so its peers are reread then
  property bool shown: false
  onShownChanged: if (shown) statusProc.run()

  function labState(d) {
    if (d.connected) return d.handshakeMin !== null && d.handshakeMin <= vpnRecentMin ? "online :: vpn" : "online"
    return d.seenMin === null ? "never seen" : "seen " + Util.ago(d.seenMin)
  }

  function labNote(d) {
    if (d.needBytes > 0) return Util.bytes(d.needBytes) + " behind"
    return d.completionPct !== null && d.completionPct < 100 ? d.completionPct + "%" : ""
  }

  function peerState(d) {
    if (d.paused) return "paused"
    if (!d.connected) return "offline"
    return d.local ? "online :: lan" : "online"
  }

  function cli(device, flag) {
    Quickshell.execDetached(["kdeconnect-cli", "--device", device.id, flag])
  }

  // phone.nu (desktop/kdeconnect), linked into ~/.local/bin as `phone`, reports its own result
  function phoneSend(verb, targets) {
    Quickshell.execDetached([Paths.bin("phone"), verb, "--notify"].concat(targets || []))
  }

  // the daemon mounts the device over sftp and opens the mount in the file manager
  function browse(device) {
    Quickshell.execDetached(["busctl", "--user", "--auto-start=no", "call", service, devicesPath + "/" + device.id + "/sftp",
      service + ".device.sftp", "startBrowsing"])
    root.done()
  }

  function folderOpen(folder) {
    Qt.openUrlExternally("file://" + folder.path)
    root.done()
  }

  function filePick(device) {
    if (pickProc.running) return
    root.done()
    pickProc.command = ["zenity", "--file-selection", "--multiple", "--separator=\n", "--title=Send to " + device.name,
      "--filename=" + Paths.home + "/"]
    pickProc.running = true
  }

  JsonProcess {
    id: statusProc
    command: [Paths.barWidget("devices-status.nu")]
    onParsed: function (d) {
      root.statusError = ""
      root.kdeconnect = d.kdeconnect || []
      root.syncthing = d.syncthing || { available: false, devices: [], folders: [] }
    }
    onFailed: function (error) { root.statusError = error }
  }

  Component.onCompleted: statusProc.run()

  // every KDE Connect signal rereads the state, at most once per throttle interval
  EventWatcher {
    command: ["gdbus", "monitor", "--session", "--dest", root.service]
    debounceMs: 5000
    throttle: true
    onFired: statusProc.run()
  }

  Process {
    id: pickProc
    stdout: StdioCollector {
      id: picked
      waitForEnd: true
    }
    onExited: function (exitCode) {
      if (exitCode !== 0) return
      var files = picked.text.split("\n").filter(function (f) { return f !== "" })
      if (files.length > 0) root.phoneSend("share", files)
    }
  }

  PanelSectionHeader {
    width: parent.width
    text: "Devices"
    suffix: root.shownCount > 0 ? "[" + root.onlineCount + "/" + root.shownCount + "]" : ""
  }

  Repeater {
    model: root.labDevices
    delegate: StatRow {
      required property var modelData
      label: modelData.name
      upper: false
      value: root.labState(modelData)
      note: root.labNote(modelData)
      dim: !modelData.connected
    }
  }

  // a device picks its own name: never markup
  Repeater {
    model: root.fromLab ? [] : root.peers
    delegate: StatRow {
      required property var modelData
      label: modelData.name
      upper: false
      value: root.peerState(modelData)
      note: modelData.connected ? Util.bytes(modelData.in + modelData.out) : ""
      dim: !modelData.connected
    }
  }

  Repeater {
    model: root.kdeconnect
    delegate: Column {
      id: device
      required property var modelData
      readonly property bool hasBattery: modelData.battery !== null
      readonly property bool low: hasBattery && !modelData.charging && modelData.battery <= Util.batteryLowPercent
      width: root.width
      spacing: Style.spacing.xs

      PanelSubHeader { width: parent.width; text: device.modelData.name; upper: false }

      StatRow {
        visible: device.hasBattery
        label: "Battery"
        value: device.modelData.battery + "%"
        note: device.modelData.charging ? "charging" : ""
        valueColor: device.low ? Colors.warnText : Colors.menu.text
      }

      StatRow {
        visible: device.modelData.signal !== null
        label: "Signal"
        value: (device.modelData.network ? device.modelData.network + " :: " : "") + device.modelData.signal + "/" + root.signalBarsMax
      }

      StatRow { visible: device.modelData.mounted; label: "Files"; value: "mounted" }

      Grid {
        width: device.width
        columns: 3
        spacing: Style.spacing.xs

        ActionButton { visible: device.modelData.actions.ring; text: "Ring"; onClicked: root.cli(device.modelData, "--ring") }
        ActionButton { visible: device.modelData.actions.ping; text: "Ping"; onClicked: root.cli(device.modelData, "--ping") }
        ActionButton { visible: device.modelData.actions.browse; text: "Browse"; onClicked: root.browse(device.modelData) }
        ActionButton { visible: device.modelData.actions.clipboard; text: "Clipboard"; onClicked: root.phoneSend("clipboard") }
        ActionButton { visible: device.modelData.actions.share; text: "Send file"; onClicked: root.filePick(device.modelData) }
      }
    }
  }

  // the shared folders last, under their own heading, apart from the devices: their rows are links, control-tall
  PanelSubHeader {
    visible: root.folders.length > 0
    width: parent.width
    text: "Syncthing folders"
    suffix: "[" + root.folders.length + "]"
  }

  Repeater {
    model: root.folders
    delegate: StatRow {
      required property var modelData
      label: modelData.label
      upper: false
      value: modelData.paused ? "paused" : (modelData.devices.length > 0 ? modelData.devices.join("/") : "local only")
      dim: modelData.paused
      clickable: true
      onActivated: root.folderOpen(modelData)
    }
  }

  StatRow { visible: root.statusError !== ""; label: "Status"; value: root.statusError; valueColor: Colors.urgentText }
}
