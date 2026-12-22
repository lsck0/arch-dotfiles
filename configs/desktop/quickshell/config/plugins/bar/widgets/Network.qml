pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Bluetooth
import Quickshell.Io
import qs.Commons
import qs.Ui

BarWidget {
  id: root

  component ToggleRow: PanelRow {
    width: parent ? parent.width : 0
    stateMarker: glyph === ""
  }

  // one network toggle as a row, its state the marker; a trailing "..." while it runs, as in the Settings rows
  component SwitchRow: ToggleRow {
    property string toggle: ""
    on: root.toggleOn(toggle)
    trailing: root.busyLabel(toggle, "")
    onActivated: root.runToggle(toggle)
  }

  // a section of toggles, its header marked when one of them cannot read its state
  component ToggleSectionHeader: PanelSectionHeader {
    property string title: ""
    property var toggles: []
    readonly property bool failed: toggles.some(name => root.toggleError(name))
    text: title + (failed ? " :: ERR" : "")
    foreground: failed ? Colors.urgentText : Colors.accentText
  }

  // a toggle's modes as one group of chips, the active one lit, the one being set marked "..." while it runs
  component ModeGroup: ButtonGroup {
    property string toggle: ""
    property var modes: []
    property string pending: ""
    fill: true
    spacing: Style.spacing.xs
    value: root.toggleState(toggle)
    options: modes.map(mode => mode.value !== pending ? mode
      : Object.assign({}, mode, { label: root.busyLabel(toggle, mode.label) }))
    onChanged: function(state) {
      if (state === value || root.toggleBusy(toggle)) return
      pending = state
      root.runToggle(toggle, "set", state)
    }
  }

  component RadioChip: Button {
    property string toggle: ""
    property string label: ""
    variant: "chip"
    focusable: true
    text: root.busyLabel(toggle, label)
    selected: root.toggleOn(toggle)
    onClicked: root.runToggle(toggle)
  }

  moduleName: "network"
  barPriority: 75
  hoverPanel: true
  hoverFill: true
  hoverCursor: Qt.ArrowCursor

  // the network toggles' status records by name; a failed refresh keeps the last ones, marked stale by their age
  property var toggles: ({})
  property real togglesUpdatedMs: 0
  property string togglesError: ""
  function toggleState(name) { return toggles[name] ? toggles[name].state : "" }
  function toggleOn(name) { return toggleState(name) === "on" }
  function toggleError(name) { return toggleState(name) === "error" }
  function toggleAvailable(name) { return !!toggles[name] && toggles[name].available }
  function toggleLabel(name, fallback) { return toggles[name] && toggles[name].label ? toggles[name].label : fallback }
  readonly property var toggleNames: ["route", "vpn", "anonymous-socks", "bluetooth", "wifi", "ethernet", "mobile", "firewall",
    "trust-network", "portal"]

  readonly property string homeVpnState: toggleState("vpn")
  readonly property string route: toggleState("route")
  readonly property bool vpnOn: homeVpnState === "on" || route === "proton"
  // traffic leaves through a tunnel: the bar glyph takes the accent
  readonly property bool tunnelled: vpnOn || route === "tor"
  readonly property bool wifiOn: toggleOn("wifi")
  readonly property bool offlineModeOn: route === "offline"
  readonly property bool portalOpen: toggleOn("portal")

  property bool detailsConnected: false
  property string connectivity: "unknown"
  readonly property bool reallyOnline: connectivity === "full" || (detailsConnected && connectivity === "unknown")
  // limited, behind a portal or offline without the offline route chosen: warn in the bar and the panel
  readonly property bool trouble: !offlineModeOn && ["limited", "portal", "none"].includes(connectivity)
  property string detailsDevice: ""
  property string detailsConnection: ""
  property string detailsIp4: ""
  property string detailsMac: ""
  property int detailsRxKbps: 0
  property int detailsTxKbps: 0

  property var rxHist: []
  property var txHist: []

  property var wifiNetworks: []
  // a dense block lists thirty networks: the strongest few show, the rest behind "All networks"
  readonly property int wifiShownCountMax: 6
  property bool wifiShowAll: false
  readonly property var wifiShown: wifiShowAll ? wifiNetworks : wifiNetworks.slice(0, wifiShownCountMax)
  // the network last asked for; connectError is that attempt's failure and belongs to no other row
  property string connectSsid: ""
  readonly property string connectingSsid: connectProc.running ? connectSsid : ""
  property string connectError: ""

  // bluez through Quickshell.Bluetooth; the section shows only while the default adapter is powered
  readonly property BluetoothAdapter btAdapter: Bluetooth.defaultAdapter // qmllint disable unresolved-type
  readonly property bool btOn: !!btAdapter && btAdapter.enabled

  // connected, then paired, then what a scan found; a discovered device without a name is noise
  readonly property var btDevices: {
    if (!btOn) return []
    var list = btAdapter.devices.values.filter(d => d.connected || d.paired || d.deviceName !== "") // qmllint disable missing-property
    function rank(d) { return d.connected ? 0 : d.paired ? 1 : 2 }
    return list.sort((a, b) => rank(a) - rank(b) || a.name.localeCompare(b.name))
  }

  // shares the panel with the Wi-Fi list: the first few, the rest behind "All devices"
  readonly property int btShownCountMax: 4
  property bool btShowAll: false
  readonly property var btShown: btShowAll ? btDevices : btDevices.slice(0, btShownCountMax)

  // a scan this panel started runs while it is open, at most btScanMaxMs; one another client started is only shown
  readonly property int btScanMaxMs: 60 * 1000
  property BluetoothAdapter btScanAdapter: null // qmllint disable unresolved-type
  readonly property bool btScanning: !!btAdapter && btAdapter.discovering

  function btScan(on) {
    if (on && btOn && !btScanAdapter) {
      btScanAdapter = btAdapter
      btAdapter.discovering = true
      btScanStop.restart()
    } else if (!on && btScanAdapter) {
      btScanStop.stop()
      btScanAdapter.discovering = false
      btScanAdapter = null
    }
  }

  // pair, then trust and connect: the intent lives here, keyed by device, so a re-sorted list keeps it
  property var btPending: []
  // address -> true: the last pair asked for here ended without a bond (rejected, timed out, wrong code)
  property var btFailed: ({})

  function btPair(device) {
    btFailed = Util.mapWithout(btFailed, device.address)
    if (btPending.indexOf(device) < 0) btPending = btPending.concat([device])
    device.pair()
  }

  function btPairDone(device, ok) {
    btPending = btPending.filter(d => d !== device)

    if (!ok) {
      btFailed = Util.mapSet(btFailed, device.address, true)
      return
    }

    device.trusted = true
    device.connect()
  }

  readonly property string btRequestText: {
    var r = BluetoothAgent.request
    if (!r) return ""

    switch (r.type) {
    case "confirm": return "Does " + r.name + " show " + r.passkey + "?"
    case "authorize": return "Allow " + r.name + " to pair?"
    case "service": return "Allow " + r.name + " to use service " + r.passkey + "?"
    case "pin": return "PIN for " + r.name
    case "passkey": return "Passkey for " + r.name
    case "display-pin": return "Type PIN " + r.passkey + " on " + r.name
    case "display-passkey": return "Type " + r.passkey + " on " + r.name + ", then Enter"
    default: return ""
    }
  }

  readonly property bool btRequestInput: !!BluetoothAgent.request
    && (BluetoothAgent.request.type === "pin" || BluetoothAgent.request.type === "passkey")

  function btIcon(icon) {
    if (icon.indexOf("headset") >= 0) return "\u{f02ce}"
    if (icon.indexOf("audio") >= 0) return "\u{f02cb}"
    if (icon.indexOf("mouse") >= 0) return "\u{f037d}"
    if (icon.indexOf("keyboard") >= 0) return "\u{f030c}"
    if (icon.indexOf("gaming") >= 0) return "\u{f0297}"
    if (icon.indexOf("phone") >= 0) return "\u{f011c}"
    if (icon.indexOf("computer") >= 0) return "\u{f0322}"

    return "\u{f00af}"
  }

  // rateSample counts KiB a second
  function speedText(kibPerSecond) { return Util.bytes(kibPerSecond * 1024) + "/s" }

  function ratesPush(rxKbps, txKbps) {
    detailsRxKbps = rxKbps
    detailsTxKbps = txKbps
    rxHist = Util.historyPush(rxHist, rxKbps)
    txHist = Util.historyPush(txHist, txKbps)
  }

  implicitWidth: trigger.implicitWidth + Style.bar.itemPaddingX * 2

  readonly property int refreshMinAgeMs: 60 * 1000
  property real lastRefreshMs: 0
  property real lastScanMs: 0

  function refreshAll() {
    lastRefreshMs = Date.now()
    togglesProc.run()
    detailsProc.run()
  }

  function refreshWifiList(rescan) {
    if (wifiScanProc.running) return
    if (rescan) lastScanMs = Date.now()
    wifiScanProc.command = [Paths.barWidget("network-wifi.nu"), "scan"].concat(rescan ? ["--rescan"] : [])
    wifiScanProc.running = true
  }

  function panelOpened() {
    var now = Date.now()
    wifiShowAll = false
    btShowAll = false
    btFailed = ({})
    // samples come only while the panel is open: a new opening starts a fresh line
    rxHist = []
    txHist = []
    rateLast = null
    if (now - lastRefreshMs >= refreshMinAgeMs || togglesError !== "") refreshAll()
    else detailsProc.run()
    refreshWifiList(now - lastScanMs >= refreshMinAgeMs)
  }

  // identity (user@realm) only for a wpa-eap network: the script's second stdin line
  function connectTo(ssid, password, identity) {
    if (connectProc.running) return
    root.connectSsid = ssid
    root.connectError = ""
    connectProc.command = [Paths.barWidget("network-wifi.nu"), "connect", "--", ssid]
    connectProc.stdinEnabled = true
    connectProc.running = true
    connectProc.write((password || "") + "\n" + (identity || "") + "\n")
    connectProc.stdinEnabled = false
  }

  // started here, not reported back yet: marked "...", presses ignored so it never flips twice; freed after busyMaxMs
  property var busyToggles: ({})
  readonly property int busyMaxMs: 5 * 60 * 1000
  function toggleBusy(name) { return busyToggles[name] === true }
  // Settings' toggle rows show the same while their toggle runs
  readonly property string busyMark: "..."
  function busyLabel(name, label) { return label + (toggleBusy(name) ? busyMark : "") }

  // scripts/toggles/toggle-<name>.nu, "toggle" unless a verb and value are given
  function runToggle(name, ...args) {
    if (toggleBusy(name)) return
    busyToggles = Util.mapSet(busyToggles, name, true)
    busyExpiry.restart()
    Quickshell.execDetached([Paths.toggle("toggle-" + name + ".nu")].concat(args.length ? args : ["toggle"]))
  }

  Timer {
    id: busyExpiry
    interval: root.busyMaxMs
    onTriggered: root.busyToggles = ({})
  }

  readonly property var routeModes: [
    { value: "direct", label: "Direct" },
    { value: "proton", label: "Proton" },
    { value: "tor", label: "Tor" },
    { value: "offline", label: "Offline" }
  ]
  readonly property var firewallModes: [
    { value: "permissive", label: "Permissive" },
    { value: "default", label: "Default" },
    { value: "restrictive", label: "Restrictive" }
  ]

  JsonProcess {
    id: togglesProc
    command: [Paths.toggle("status.nu")].concat(root.toggleNames)
    // a run at login can die before the session is up; without a retry the bar keeps "x ERR" until a network event
    retryDelaysMs: [2, 5, 10, 30, 60].map(function (s) { return s * 1000 })
    onParsed: function (data) {
      if (!Util.isList(data)) {
        root.togglesError = "bad json"
        togglesProc.retryStart()
        return
      }
      togglesProc.retryStop()
      var next = {}
      for (let i = 0; i < data.length; i++) if (data[i] && data[i].name) next[data[i].name] = data[i]
      root.toggles = next
      root.togglesError = ""
      root.togglesUpdatedMs = Date.now()
    }
    onFailed: root.togglesError = "bad json"
  }

  Component.onCompleted: refreshAll()

  JsonProcess {
    id: detailsProc
    command: [Paths.barWidget("network-details.nu")]
    onParsed: function(d) {
      root.detailsConnected = !!d.connected
      root.connectivity = d.connectivity || "unknown"
      root.detailsDevice = d.device || ""
      root.detailsConnection = d.connection || ""
      root.detailsIp4 = d.ip4 || ""
      root.detailsMac = d.mac || ""
    }
  }

  JsonProcess {
    id: wifiScanProc
    onParsed: function(data) { root.wifiNetworks = Util.isList(data) ? data : [] }
  }

  // a failure names stderr's text, else its exit code
  CollectedProcess {
    id: connectProc
    onExited: function(exitCode) {
      if (exitCode === 0) {
        root.connectError = ""
        Qt.callLater(function() { root.refreshWifiList(false); root.refreshAll() })
      } else root.connectError = connectProc.errText.trim() || "connect failed (exit " + exitCode + ")"
    }
  }

  EventWatcher {
    id: nmMonitor
    command: ["nmcli", "monitor"]
    onFired: root.refreshAll()
  }

  Connections {
    target: ToggleEvents

    function onChanged(script) {
      var name = script.replace(/^toggle-(.*)\.nu$/, "$1")
      if (root.toggleBusy(name)) root.busyToggles = Util.mapWithout(root.busyToggles, name)
      if (root.toggleNames.indexOf(name) >= 0) nmMonitor.queue()
    }
  }

  // Wi-Fi turned on with the panel open: scan now and again once the radio is up, the first rescan can be too early
  onWifiOnChanged: if (wifiOn && panel.visible) {
    refreshWifiList(true)
    wifiSettleScan.restart()
  }

  Timer {
    id: wifiSettleScan
    interval: 3000
    onTriggered: if (root.wifiOn && panel.visible) root.refreshWifiList(true)
  }

  Timer {
    id: btScanStop
    interval: root.btScanMaxMs
    onTriggered: root.btScan(false)
  }

  Connections {
    target: panel

    function onShownChanged() {
      if (!panel.shown) root.btScan(false)
      BluetoothAgent.viewers += panel.shown ? 1 : -1
    }
  }

  Component.onDestruction: {
    btScan(false)
    if (panel.shown) BluetoothAgent.viewers -= 1
  }

  Instantiator {
    model: root.btPending
    delegate: Connections {
      required property BluetoothDevice modelData
      target: modelData
      function onPairedChanged() { if (modelData.paired) root.btPairDone(modelData, true) }
      function onPairingChanged() { if (!modelData.pairing && !modelData.paired) root.btPairDone(modelData, false) }
    }
  }

  // throughput from the kernel's counters while the panel shows; the first delta comes soon after an opening, so the
  // rows never wait a whole sample for a reading
  readonly property int rateSampleMs: 2000
  readonly property int rateFirstSampleMs: 300
  property var rateLast: null
  readonly property int netDevTxField: 8

  function rateSample(text) {
    var prefix = root.detailsDevice + ":"
    var line = text.split("\n").find(l => l.trim().startsWith(prefix))
    if (!line) return
    var fields = line.trim().slice(prefix.length).trim().split(/\s+/)
    var next = { device: root.detailsDevice, rx: Number(fields[0]), tx: Number(fields[root.netDevTxField]), ms: Date.now() }
    var last = root.rateLast
    root.rateLast = next
    if (!last || last.device !== next.device || next.ms <= last.ms) return
    var seconds = (next.ms - last.ms) / 1000
    root.ratesPush(Math.max(0, Math.round((next.rx - last.rx) / seconds / 1024)),
      Math.max(0, Math.round((next.tx - last.tx) / seconds / 1024)))
  }

  FileView {
    id: netDev
    path: "/proc/net/dev"
    preload: false
    printErrors: false
    onLoaded: root.rateSample(text())
  }

  Timer {
    interval: root.rxHist.length > 0 ? root.rateSampleMs : root.rateFirstSampleMs
    running: panel.visible && root.detailsDevice !== ""
    repeat: true
    triggeredOnStart: true
    onTriggered: netDev.reload()
  }

  readonly property bool onEthernet: detailsDevice.indexOf("en") === 0 || detailsDevice.indexOf("eth") === 0

  readonly property string statusIcon: {
    if (offlineModeOn) return "\u{f072}"
    // tor has its own glyph (md-incognito): the accent alone does not tell it from a vpn
    if (route === "tor") return "\u{f05f9}"
    if (vpnOn) return "\u{f023}"
    if (!detailsConnected || connectivity === "none") return "\u{f0319}"
    if (connectivity === "limited" || connectivity === "portal") return "\u{f071}"

    return onEthernet ? "\u{f0318}" : "\u{f1eb}"
  }

  readonly property string connectivityLabel: {
    switch (connectivity) {
    case "full": return "online"
    case "limited": return "no internet"
    case "portal": return "captive portal"
    case "none": return "offline"
    default: return root.detailsConnected ? "online" : "unknown"
    }
  }

  BarTrigger {
    id: trigger
    glyph: root.statusIcon
    glyphColor: root.trouble ? Colors.warnText : root.tunnelled ? Colors.accentText : Colors.bar.text
    glyphGlow: root.tunnelled && !root.trouble

    DataState {
      anchors.verticalCenter: parent.verticalCenter
      loading: togglesProc.running
      error: root.togglesError
      updatedMs: root.togglesUpdatedMs
    }
  }

  HoverPanel {
    id: panel
    anchorWidget: root
    onOpened: root.panelOpened()
    pinned: !!BluetoothAgent.request
    title: "Network"
    implicitWidth: Style.panelWidth.normal

    Column {
      id: content
      width: parent.width
      spacing: Style.spacing.xs

      PanelSectionHeader { visible: root.detailsConnected; text: "Details" }

      Column {
        width: content.width
        spacing: Style.spacing.xs
        visible: root.detailsConnected

        StatRow {
          label: "Status"
          value: root.connectivityLabel + (root.onEthernet ? " :: LAN" : " :: Wi-Fi")
          valueColor: root.trouble ? Colors.warnText : Colors.menu.text
        }

        StatRow {
          label: "Device"
          value: root.detailsDevice + (root.detailsConnection ? " (" + root.detailsConnection + ")" : "")
          valueElide: Text.ElideLeft
        }

        StatRow { label: "IP"; value: root.detailsIp4 || "--" }
        StatRow { label: "MAC"; value: root.detailsMac || "--" }
      }

      PanelSeparator { visible: root.detailsConnected }
      PanelSectionHeader { visible: root.detailsConnected; text: "Throughput" }

      Column {
        visible: root.detailsConnected
        width: content.width
        spacing: Style.spacing.xs

        StatRow { label: "rx"; value: root.speedText(root.detailsRxKbps) }
        Sparkline { width: parent.width; height: Style.space(30); values: root.rxHist }

        StatRow { label: "tx"; value: root.speedText(root.detailsTxKbps) }
        Sparkline { width: parent.width; height: Style.space(30); values: root.txHist; color: Colors.menu.text }
      }

      PanelSeparator { visible: root.detailsConnected && root.wifiOn }
      // with the radio off there is nothing to list: the RADIOS section turns it on
      PanelSectionHeader { visible: root.wifiOn; text: "Wi-Fi networks" }

      Column {
        visible: root.wifiOn
        width: content.width
        spacing: Style.spacing.xxs

        Repeater {
          // keyed by ssid: a rescan keeps the row whose password field is open, typed text and focus included
          model: ScriptModel { values: root.wifiShown; objectProp: "ssid" }
          delegate: Column {
            id: wifiNet
            required property var modelData
            width: content.width

            PanelRow {
              id: netRow
              property bool pendingConnect: false
              readonly property bool connecting: root.connectingSsid === wifiNet.modelData.ssid
              readonly property bool connectFailed: root.connectError !== "" && root.connectSsid === wifiNet.modelData.ssid
              width: parent.width
              on: wifiNet.modelData.active
              upper: false
              glyph: wifiNet.modelData.active ? "*" : (wifiNet.modelData.secure ? "\u{f023}" : "\u{f1eb}")
              label: wifiNet.modelData.ssid
              trailing: connecting ? "connecting"
                : (wifiNet.modelData.known && !wifiNet.modelData.active ? "saved :: " : "") + wifiNet.modelData.signal + "%"
              activeFocusOnTab: !wifiNet.modelData.active
              onActivated: activate()

              function submit() {
                root.connectTo(wifiNet.modelData.ssid, pwInput.text, idInput.text)
                netRow.pendingConnect = false
              }

              function activate() {
                if (wifiNet.modelData.active) return
                // open or saved: the profile's own secret; a wrong one fails into connectError, then the field shows
                if (!wifiNet.modelData.secure || (wifiNet.modelData.known && !netRow.pendingConnect && !netRow.connectFailed)) {
                  root.connectTo(wifiNet.modelData.ssid, "")
                  return
                }
                netRow.pendingConnect = !netRow.pendingConnect
                if (netRow.pendingConnect) Qt.callLater(wifiNet.modelData.enterprise ? idInput.forceActiveFocus : pwInput.forceActiveFocus)
              }
            }

            Row {
              visible: netRow.pendingConnect && !wifiNet.modelData.active && !!wifiNet.modelData.enterprise
              width: parent.width
              leftPadding: Style.spacing.sm
              bottomPadding: Style.spacing.xs

              TextField {
                id: idInput
                width: parent.width - parent.leftPadding
                placeholderText: "user@university.edu"
                onAccepted: pwInput.forceActiveFocus()
              }
            }

            Row {
              visible: netRow.pendingConnect && !wifiNet.modelData.active
              width: parent.width
              spacing: Style.spacing.xs
              leftPadding: Style.spacing.sm

              TextField {
                id: pwInput
                width: parent.width - parent.leftPadding - connectButton.width - parent.spacing
                password: true
                placeholderText: "password"
                onAccepted: netRow.submit()
              }
              Button {
                id: connectButton
                anchors.verticalCenter: parent.verticalCenter
                variant: "action"
                focusable: true
                text: "Connect"
                onClicked: netRow.submit()
              }
            }
          }
        }

        PanelRow {
          visible: root.wifiShown.length < root.wifiNetworks.length
          width: content.width
          label: "All networks"
          trailing: "+" + (root.wifiNetworks.length - root.wifiShown.length)
          onActivated: root.wifiShowAll = true
        }

        Label {
          visible: root.wifiNetworks.length === 0 || wifiScanProc.running
          text: wifiScanProc.running ? "> SCANNING" : "> NO NETWORKS"
          dim: true
          caption: true
        }

        Label {
          visible: root.connectError !== ""
          width: content.width
          wrapMode: Text.Wrap
          text: root.connectError
          color: Colors.urgentText
          caption: true
        }
      }

      PanelSeparator { visible: root.btOn }
      // with the adapter off there is nothing to list: the RADIOS section turns it on
      PanelSectionHeader { visible: root.btOn; text: "Bluetooth" }

      Column {
        visible: root.btOn
        width: content.width
        spacing: Style.spacing.xxs

        // the pairing agent's open question: a code to compare or type, a PIN to enter, a pairing or service to allow
        Column {
          visible: !!BluetoothAgent.request
          width: content.width
          spacing: Style.spacing.xs
          bottomPadding: Style.spacing.xs

          Label {
            // the device picks its name: plain text
            width: parent.width
            leftPadding: Style.spacing.sm
            wrapMode: Text.Wrap
            text: root.btRequestText
            color: Colors.accentText
          }

          Row {
            width: parent.width
            spacing: Style.spacing.xs
            leftPadding: Style.spacing.sm

            TextField {
              id: btCodeInput
              visible: root.btRequestInput
              width: parent.width - parent.leftPadding - btAccept.width - btReject.width - parent.spacing * 2
              placeholderText: BluetoothAgent.request && BluetoothAgent.request.type === "passkey" ? "000000" : "PIN"
              inputMethodHints: BluetoothAgent.request && BluetoothAgent.request.type === "passkey" ? Qt.ImhDigitsOnly : Qt.ImhNone
              onAccepted: btAccept.clicked()
            }

            Button {
              id: btAccept
              visible: BluetoothAgent.needsAnswer
              anchors.verticalCenter: parent.verticalCenter
              variant: "action"
              focusable: true
              text: root.btRequestInput ? "Pair" : "Accept"

              onClicked: {
                BluetoothAgent.respond(true, btCodeInput.text)
                btCodeInput.text = ""
              }
            }

            Button {
              id: btReject
              anchors.verticalCenter: parent.verticalCenter
              variant: "action"
              focusable: true
              text: BluetoothAgent.needsAnswer ? "Reject" : "Dismiss"

              onClicked: {
                BluetoothAgent.respond(false)
                btCodeInput.text = ""
              }
            }
          }
        }

        Repeater {
          // diffed by device: a re-sort keeps rows, their focus and hover
          model: ScriptModel { values: root.btShown }
          delegate: PanelRow {
            id: btRow
            required property BluetoothDevice modelData
            readonly property int deviceState: modelData.state // qmllint disable unresolved-type
            readonly property bool busy: modelData.pairing || deviceState === BluetoothDeviceState.Connecting
              || deviceState === BluetoothDeviceState.Disconnecting
            width: content.width
            on: modelData.connected
            upper: false
            failed: root.btFailed[modelData.address] === true
            controlHovered: btForget.hot
            glyph: root.btIcon(modelData.icon)
            label: modelData.name
            trailing: {
              var d = btRow.modelData
              if (d.pairing) return "pairing"
              if (btRow.deviceState === BluetoothDeviceState.Connecting) return "connecting"
              if (btRow.deviceState === BluetoothDeviceState.Disconnecting) return "disconnecting"
              if (btRow.failed) return "pairing failed"
              var battery = d.batteryAvailable ? " :: " + Math.round(d.battery * 100) + "%" : ""
              // a press disconnects: say so where the press lands
              if (d.connected) return (btRow.activeFocus || (btRow.hovered && !btForget.hot) ? "disconnect" : "connected") + battery
              return d.paired ? "saved" : "new"
            }
            Keys.onDeletePressed: btRow.forget()
            onActivated: {
              if (busy) return
              if (modelData.connected) modelData.disconnect()
              else if (modelData.paired) modelData.connect()
              else root.btPair(modelData)
            }
            onSecondaryActivated: forget()

            function forget() {
              if (modelData.paired) modelData.forget()
            }

            // its place stays reserved on a paired row, so the status does not jump under the pointer
            Button {
              id: btForget
              visible: btRow.modelData.paired
              opacity: btRow.hovered || btRow.activeFocus ? 1 : 0
              variant: "icon"
              iconText: "\u{f0156}"
              tooltipText: "Forget"
              onClicked: btRow.forget()
            }
          }
        }

        PanelRow {
          visible: root.btShown.length < root.btDevices.length
          width: content.width
          label: "All devices"
          trailing: "+" + (root.btDevices.length - root.btShown.length)
          onActivated: root.btShowAll = true
        }

        Label {
          visible: root.btDevices.length === 0
          text: root.btScanning ? "> SCANNING" : "> NO DEVICES"
          dim: true
          caption: true
        }

        ToggleRow {
          label: root.btScanning ? "Scanning for devices" : "Scan for devices"
          on: root.btScanning
          onActivated: root.btScan(!root.btScanAdapter)
        }
      }

      PanelSeparator {}
      ToggleSectionHeader { title: "Firewall"; toggles: ["firewall", "trust-network", "portal"] }
      ModeGroup { width: content.width; modes: root.firewallModes; toggle: "firewall" }

      // trusting lifts the lockdown on this link: the gateway joins networkmanager's trusted_gateways (home stays home)
      SwitchRow {
        visible: root.toggleAvailable("trust-network")
        label: root.toggleLabel("trust-network", "Trusted network")
        toggle: "trust-network"
      }

      // offered while NM reports a portal or one is open: tor and strict dot keep its login page out of reach
      SwitchRow {
        visible: root.toggleAvailable("portal") && (root.connectivity === "portal" || root.portalOpen)
        label: root.toggleLabel("portal", "Captive portal")
        toggle: "portal"
      }

      PanelSeparator {}
      ToggleSectionHeader { title: "Route"; toggles: ["route", "vpn", "anonymous-socks"] }

      // the homelab chip toggles alone: wg0 is a full tunnel (AllowedIPs 0.0.0.0/0), so the internet goes out home
      Row {
        width: content.width
        spacing: Style.spacing.xs

        ModeGroup {
          width: parent.width - (homelabChip.visible ? homelabChip.width + parent.spacing : 0)
          modes: root.routeModes
          toggle: "route"
        }

        RadioChip {
          id: homelabChip
          visible: root.toggleAvailable("vpn")
          label: "+ Homelab"
          toggle: "vpn"
        }
      }

      // the SOCKS pool listens on lo, beside any route
      SwitchRow { label: "Anonymous SOCKS"; toggle: "anonymous-socks" }

      PanelSeparator { visible: radios.visibleChildren.length > 0 }

      ToggleSectionHeader {
        visible: radios.visibleChildren.length > 0
        title: "Radios"
        toggles: ["wifi", "ethernet", "mobile", "bluetooth"]
      }

      // one chip per radio, lit while it is on; a radio the machine lacks has none. Wi-Fi keeps its casing (AGENTS.md), so the row of radios keeps theirs alike
      Flow {
        id: radios
        width: content.width
        spacing: Style.spacing.xs

        RadioChip { visible: root.toggleAvailable("wifi"); label: "Wi-Fi"; upper: false; toggle: "wifi" }
        RadioChip { visible: root.toggleAvailable("ethernet"); label: "Ethernet"; upper: false; toggle: "ethernet" }
        RadioChip { visible: root.toggleAvailable("mobile"); label: "Mobile"; upper: false; toggle: "mobile" }
        RadioChip { visible: root.toggleAvailable("bluetooth"); label: "Bluetooth"; upper: false; toggle: "bluetooth" }
      }

      PanelSeparator {}
      PanelSectionHeader { text: "Tools" }

      ToggleRow {
        label: "Internet speed test"
        glyph: "\u{f04c5}"
        onActivated: root.summon("panel.speedtest", "{}")
      }

      ToggleRow {
        visible: root.detailsConnected && !root.onEthernet
        label: "Share Wi-Fi (QR)"
        glyph: "\u{f0432}"
        onActivated: root.summon("panel.wifiqr", JSON.stringify({ iface: root.detailsDevice }))
      }
    }
  }
}
