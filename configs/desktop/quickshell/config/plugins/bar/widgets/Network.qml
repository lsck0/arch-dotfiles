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

  // one network toggle as a row, its state the marker; it takes the state a press asks for at once, a spinner while it runs
  component SwitchRow: ToggleRow {
    property string toggle: ""
    on: root.toggleOn(toggle)
    busy: root.toggleBusy(toggle)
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

  // a toggle's modes as one group of chips: the one pressed is lit at once and spins while it is set
  component ModeGroup: ButtonGroup {
    property string toggle: ""
    property var modes: []
    fill: true
    spacing: Style.spacing.xs
    value: root.toggleState(toggle)
    options: modes.map(mode => Object.assign({}, mode, { busy: mode.value === value && root.toggleBusy(toggle) }))
    onChanged: function(state) {
      if (state === value || root.toggleBusy(toggle)) return
      root.runToggle(toggle, "set", state)
    }
  }

  component RadioChip: Button {
    property string toggle: ""
    property string label: ""
    variant: "chip"
    focusable: true
    text: label
    busy: root.toggleBusy(toggle)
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
  // name -> the state a press asked for, shown until the toggle's own read lands: the press never waits for the script
  property var expected: ({})
  function toggleState(name) {
    console.assert(typeof name === "string", "toggleState: takes a toggle's name, not", name)
    console.assert(!name.startsWith("toggle-"), "toggleState: takes the short name, not the script's", name)
    if (expected[name] !== undefined) return expected[name]
    return toggles[name] ? toggles[name].state : ""
  }
  function toggleOn(name) {
    console.assert(!name.endsWith(".nu"), "toggleOn: takes the short name, not the script's", name)
    console.assert(name !== "route", "toggleOn: the route is one of four, never on")
    return toggleState(name) === "on"
  }
  function toggleError(name) {
    console.assert(typeof name === "string", "toggleError: takes a toggle's name, not", name)
    console.assert(!name.endsWith(".nu"), "toggleError: takes the short name, not the script's", name)
    return toggleState(name) === "error"
  }
  function toggleAvailable(name) {
    console.assert(typeof name === "string", "toggleAvailable: takes a toggle's name, not", name)
    console.assert(!name.includes("/"), "toggleAvailable: takes a name, not a path", name)
    return !!toggles[name] && toggles[name].available
  }
  function toggleLabel(name, fallback) {
    console.assert(typeof name === "string", "toggleLabel: takes a toggle's name, not", name)
    console.assert(!!fallback, "toggleLabel: a row without a label until the first read", name)
    return toggles[name] && toggles[name].label ? toggles[name].label : fallback
  }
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

  // network-details.nu's answer; offline it leaves the device's keys out, which take the values here
  readonly property var detailsEmpty: ({ connected: false, connectivity: "unknown", device: "", connection: "", ip4: "", mac: "" })
  property var details: detailsEmpty
  readonly property string connectivity: details.connectivity
  // limited, behind a portal or offline without the offline route chosen: warn in the bar and the panel
  readonly property bool trouble: !offlineModeOn && ["limited", "portal", "none"].includes(connectivity)

  // throughput in KiB a second
  property int rxRate: 0
  property int txRate: 0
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
  property string forgetSsid: ""
  readonly property string forgettingSsid: forgetProc.running ? forgetSsid : ""
  property string forgetError: ""

  // bluez through Quickshell.Bluetooth; the section shows only while the default adapter is powered
  readonly property BluetoothAdapter btAdapter: Bluetooth.defaultAdapter // qmllint disable unresolved-type
  readonly property bool btOn: !!btAdapter && btAdapter.enabled

  // connected, then paired, then what a scan found; a discovered device without a name is noise
  readonly property var btDevices: {
    if (!btOn) return []
    var list = btAdapter.devices.values.filter(d => d.connected || d.paired || d.deviceName !== "") // qmllint disable missing-property
    function rank(d) {
      console.assert(!!d, "rank: no device")
      console.assert(typeof d.connected === "boolean", "rank: takes a bluetooth device, not", d)
      return d.connected ? 0 : d.paired ? 1 : 2
    }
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
    console.assert(typeof on === "boolean", "btScan: on is no boolean but", on)
    if (on && btOn && !btScanAdapter) {
      btScanAdapter = btAdapter
      console.assert(btScanAdapter !== null, "btScan: nobody would stop the scan")
      btAdapter.discovering = true
      btScanStop.restart()
    } else if (!on && btScanAdapter) {
      btScanStop.stop()
      btScanAdapter.discovering = false
      btScanAdapter = null
      console.assert(!btScanStop.running, "btScan: a stop is due with no scan")
    }
  }

  // pair, then trust and connect: the intent lives here, keyed by device, so a re-sorted list keeps it
  property var btPending: []
  // address -> true: the last pair asked for here ended without a bond (rejected, timed out, wrong code)
  property var btFailed: ({})

  function btPair(device) {
    console.assert(!!device, "btPair: no device")
    btFailed = Util.mapWithout(btFailed, device.address)
    if (btPending.indexOf(device) < 0) btPending = btPending.concat([device])
    console.assert(btPending.includes(device), "btPair: the pairing's end finds no start", device.address)
    device.pair()
  }

  function btPairDone(device, ok) {
    console.assert(typeof ok === "boolean", "btPairDone: ok is no boolean but", ok)
    btPending = btPending.filter(d => d !== device)
    console.assert(!btPending.includes(device), "btPairDone: still counts as pairing", device.address)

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
    console.assert(typeof icon === "string", "btIcon: takes an icon's name, not", icon)
    console.assert(!icon.includes("/"), "btIcon: takes a name, not a path", icon)
    if (icon.indexOf("headset") >= 0) return "\u{f02ce}"
    if (icon.indexOf("audio") >= 0) return "\u{f02cb}"
    if (icon.indexOf("mouse") >= 0) return "\u{f037d}"
    if (icon.indexOf("keyboard") >= 0) return "\u{f030c}"
    if (icon.indexOf("gaming") >= 0) return "\u{f0297}"
    if (icon.indexOf("phone") >= 0) return "\u{f011c}"
    if (icon.indexOf("computer") >= 0) return "\u{f0322}"

    return "\u{f00af}"
  }

  function speedText(kibPerSecond) {
    console.assert(typeof kibPerSecond === "number", "speedText: takes a rate, not", kibPerSecond)
    console.assert(kibPerSecond >= 0, "speedText: a rate below none", kibPerSecond)
    return Util.bytes(kibPerSecond * 1024) + "/s"
  }

  implicitWidth: trigger.implicitWidth + Style.bar.itemPaddingX * 2

  readonly property int refreshMinAgeMs: 60 * 1000
  property real lastRefreshMs: 0
  property real lastScanMs: 0

  function refreshAll() {
    console.assert(refreshMinAgeMs > rateSampleMs, "refreshAll: a full read as often as a sample", refreshMinAgeMs)
    lastRefreshMs = Date.now()
    console.assert(lastRefreshMs > 0, "refreshAll: the next opening reads it all again")
    togglesProc.run()
    detailsProc.run()
  }

  function refreshWifiList(rescan) {
    console.assert(typeof rescan === "boolean", "refreshWifiList: rescan is no boolean but", rescan)
    if (wifiScanProc.running) return
    if (rescan) lastScanMs = Date.now()
    wifiScanProc.command = [Paths.barWidget("network-wifi.nu"), "scan"].concat(rescan ? ["--rescan"] : [])
    console.assert(wifiScanProc.command.length === (rescan ? 3 : 2),
      "refreshWifiList: rescans when not asked, or the reverse", rescan)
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
    console.assert(!wifiShowAll, "panelOpened: opens unfolded")
    console.assert(rxHist.length === txHist.length, "panelOpened: one line is ahead of the other", rxHist.length)
    if (now - lastRefreshMs >= refreshMinAgeMs || togglesError !== "") refreshAll()
    else detailsProc.run()
    refreshWifiList(now - lastScanMs >= refreshMinAgeMs)
  }

  // identity (user@realm) only for a wpa-eap network: the script's second stdin line
  function connectTo(ssid, password, identity) {
    console.assert(typeof ssid === "string", "connectTo: takes a network's name, not", ssid)
    console.assert(password !== undefined, "connectTo: an open network passes an empty password", ssid)
    if (connectProc.running) return
    root.connectSsid = ssid
    root.connectError = ""
    root.forgetError = ""
    connectProc.command = [Paths.barWidget("network-wifi.nu"), "connect", "--", ssid]
    connectProc.stdinEnabled = true
    connectProc.running = true
    connectProc.write((password || "") + "\n" + (identity || "") + "\n")
    connectProc.stdinEnabled = false
  }

  function forgetWifi(ssid) {
    console.assert(typeof ssid === "string", "forgetWifi: takes a network's name, not", ssid)
    console.assert(ssid !== "", "forgetWifi: no network")
    if (forgetProc.running) return
    root.forgetSsid = ssid
    root.forgetError = ""
    forgetProc.command = [Paths.barWidget("network-wifi.nu"), "forget", "--", ssid]
    forgetProc.running = true
  }

  // started here, not settled yet: spinning, presses ignored so it never flips twice; freed after busyMaxMs
  property var busyToggles: ({})
  readonly property int busyMaxMs: 5 * 60 * 1000
  function toggleBusy(name) {
    console.assert(typeof name === "string", "toggleBusy: takes a toggle's name, not", name)
    console.assert(Util.isPlainObject(busyToggles), "toggleBusy: the busy ones are no map", busyToggles)
    return busyToggles[name] === true
  }

  // the state a press leads to: a named one, or the other side of an on/off toggle; "" for what cannot be told
  function wantedState(name, args) {
    console.assert(Array.isArray(args), "wantedState: the arguments are no list", args)
    console.assert(typeof name === "string", "wantedState: takes a toggle's name, not", name)
    if (args[0] === "set" && args.length === 2) return args[1]
    if (args[0] === "on" || args[0] === "off") return args[0]
    if (args.length > 0 && args[0] !== "toggle") return ""
    const now = toggleState(name)
    return now === "on" ? "off" : now === "off" ? "on" : ""
  }

  // scripts/toggles/toggle-<name>.nu, "toggle" unless a verb and value are given
  function runToggle(name, ...args) {
    console.assert(!!name, "runToggle: no toggle")
    console.assert(args.every(arg => typeof arg === "string"), "runToggle: an argument that is no text", name, args)
    if (toggleBusy(name)) return
    const want = wantedState(name, args)
    if (want !== "") expected = Util.mapSet(expected, name, want)
    busyToggles = Util.mapSet(busyToggles, name, true)
    busyExpiry.restart()
    Quickshell.execDetached([Paths.toggle("toggle-" + name + ".nu")].concat(args.length ? args : ["toggle"]))
  }

  // the script ended, well or not: its own state is read once, and the press's guess gives way to it
  property var settling: []
  function settle(name) {
    console.assert(typeof name === "string", "settle: takes a toggle's name, not", name)
    if (settling.indexOf(name) < 0) settling = settling.concat([name])
    settleNext()
  }
  function settleNext() {
    if (settleProc.running || settling.length === 0) return
    console.assert(typeof settling[0] === "string", "settleNext: waits for no toggle", settling)
    settleProc.command = [Paths.toggle("status.nu"), settling[0]]
    console.assert(settleProc.command.length === 2, "settleNext: reads more than the one toggle", settleProc.command)
    settleProc.run()
  }
  function settled(data) {
    console.assert(settling.length > 0, "settled: a read nobody waited for", data)
    const name = settling[0]
    console.assert(typeof name === "string", "settled: the read belongs to no toggle", settling)
    settling = settling.slice(1)
    if (Util.isList(data)) {
      const next = Object.assign({}, toggles)
      for (let i = 0; i < data.length; i++) if (data[i] && data[i].name) next[data[i].name] = data[i]
      toggles = next
    }
    expected = Util.mapWithout(expected, name)
    busyToggles = Util.mapWithout(busyToggles, name)
    settleNext()
  }

  Timer {
    id: busyExpiry
    interval: root.busyMaxMs
    onTriggered: {
      root.busyToggles = ({})
      root.expected = ({})
    }
  }

  JsonProcess {
    id: settleProc
    onParsed: function (data) { root.settled(data) }
    onFailed: root.settled(null)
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
    onParsed: function(data) { root.details = Object.assign({}, root.detailsEmpty, data) }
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

  CollectedProcess {
    id: forgetProc
    onExited: function(exitCode) {
      if (exitCode !== 0) root.forgetError = forgetProc.errText.trim() || "forget failed (exit " + exitCode + ")"
      Qt.callLater(function() { root.refreshWifiList(false) })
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
      console.assert(!name.startsWith("toggle-"), "onChanged: the script's name is not cut", script)
      console.assert(name !== "", "onChanged: no toggle", script)
      if (root.toggleBusy(name)) root.settle(name)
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
      console.assert(panel.shown || root.btScanAdapter === null, "onShownChanged: a closed panel goes on scanning")
      BluetoothAgent.viewers += panel.shown ? 1 : -1
      console.assert(BluetoothAgent.viewers >= 0,
        "onShownChanged: closed more often than opened", BluetoothAgent.viewers)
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
      function onPairedChanged() {
        console.assert(!!modelData, "onPairedChanged: no device")
        console.assert(typeof modelData.paired === "boolean",
          "onPairedChanged: takes a bluetooth device, not", modelData)
        if (modelData.paired) root.btPairDone(modelData, true)
      }
      function onPairingChanged() {
        console.assert(!!modelData, "onPairingChanged: no device")
        console.assert(typeof modelData.pairing === "boolean",
          "onPairingChanged: takes a bluetooth device, not", modelData)
        if (!modelData.pairing && !modelData.paired) root.btPairDone(modelData, false)
      }
    }
  }

  // throughput from the kernel's counters while the panel shows; the first delta comes soon after an opening, so the
  // rows never wait a whole sample for a reading
  readonly property int rateSampleMs: 2000
  readonly property int rateFirstSampleMs: 300
  property var rateLast: null
  readonly property int netDevTxField: 8

  function rateSample(text) {
    console.assert(typeof text === "string", "rateSample: takes the interface table's text, not", text)
    var prefix = root.details.device + ":"
    var line = text.split("\n").find(l => l.trim().startsWith(prefix))
    if (!line) return
    var fields = line.trim().slice(prefix.length).trim().split(/\s+/)
    var next = { device: root.details.device, rx: Number(fields[0]), tx: Number(fields[root.netDevTxField]), ms: Date.now() }
    var last = root.rateLast
    root.rateLast = next
    if (!last || last.device !== next.device || next.ms <= last.ms) return
    var seconds = (next.ms - last.ms) / 1000
    console.assert(seconds > 0, "rateSample: two samples at once", seconds)
    root.rxRate = Math.max(0, Math.round((next.rx - last.rx) / seconds / 1024))
    root.txRate = Math.max(0, Math.round((next.tx - last.tx) / seconds / 1024))
    root.rxHist = Util.historyPush(root.rxHist, root.rxRate)
    root.txHist = Util.historyPush(root.txHist, root.txRate)
    console.assert(root.rxHist.length === root.txHist.length,
      "rateSample: one line is ahead of the other", root.rxHist.length)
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
    running: panel.visible && root.details.device !== ""
    repeat: true
    triggeredOnStart: true
    onTriggered: netDev.reload()
  }

  readonly property bool onEthernet: details.device.indexOf("en") === 0 || details.device.indexOf("eth") === 0

  readonly property string statusIcon: {
    if (offlineModeOn) return "\u{f072}"
    // tor has its own glyph (md-incognito): the accent alone does not tell it from a vpn
    if (route === "tor") return "\u{f05f9}"
    if (vpnOn) return "\u{f023}"
    if (!details.connected || connectivity === "none") return "\u{f0319}"
    if (connectivity === "limited" || connectivity === "portal") return "\u{f071}"

    return onEthernet ? "\u{f0318}" : "\u{f1eb}"
  }

  readonly property string connectivityLabel: {
    switch (connectivity) {
    case "full": return "online"
    case "limited": return "no internet"
    case "portal": return "captive portal"
    case "none": return "offline"
    default: return root.details.connected ? "online" : "unknown"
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

      PanelSectionHeader { visible: root.details.connected; text: "Details" }

      Column {
        width: content.width
        spacing: Style.spacing.xs
        visible: root.details.connected

        StatRow {
          label: "Status"
          value: root.connectivityLabel + (root.onEthernet ? " :: LAN" : " :: Wi-Fi")
          valueColor: root.trouble ? Colors.warnText : Colors.menu.text
        }

        StatRow {
          label: "Device"
          value: root.details.device + (root.details.connection ? " (" + root.details.connection + ")" : "")
          valueElide: Text.ElideLeft
        }

        StatRow { label: "IP"; value: root.details.ip4 || "--" }
        StatRow { label: "MAC"; value: root.details.mac || "--" }
      }

      PanelSeparator { visible: root.details.connected }
      PanelSectionHeader { visible: root.details.connected; text: "Throughput" }

      Column {
        visible: root.details.connected
        width: content.width
        spacing: Style.spacing.xs

        StatRow { label: "rx"; value: root.speedText(root.rxRate) }
        Sparkline { width: parent.width; height: Style.space(30); values: root.rxHist }

        StatRow { label: "tx"; value: root.speedText(root.txRate) }
        Sparkline { width: parent.width; height: Style.space(30); values: root.txHist; color: Colors.menu.text }
      }

      PanelSeparator { visible: root.details.connected && root.wifiOn }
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
              trailing: confirming ? "forget" : connecting ? "connecting"
                : (wifiNet.modelData.known && !wifiNet.modelData.active ? "saved :: " : "")
                  + (wifiNet.modelData.near ? wifiNet.modelData.signal + "%" : "out of range")
              busy: root.forgettingSsid === wifiNet.modelData.ssid
              confirming: forgetArm.armed
              controlHovered: netForget.hot
              activeFocusOnTab: !wifiNet.modelData.active || wifiNet.modelData.known
              onActivated: activate()
              onSecondaryActivated: askForget()
              onActiveFocusChanged: if (!activeFocus) forgetArm.disarm()
              Keys.onDeletePressed: askForget()
              Keys.onPressed: function(event) { forgetArm.answer(event) }

              readonly property ConfirmArm forgetArm: ConfirmArm {
                onConfirmed: function(ssid) { root.forgetWifi(ssid) }
              }

              // arms only: a held key or a second right click never confirms
              function askForget() {
                console.assert(wifiNet.modelData.ssid !== "", "askForget: no network")
                if (!wifiNet.modelData.known || root.forgettingSsid !== "") return
                netRow.forceActiveFocus()
                forgetArm.arm(wifiNet.modelData.ssid)
                console.assert(netRow.confirming, "askForget: the row does not ask", wifiNet.modelData.ssid)
              }

              function submit() {
                console.assert(wifiNet.modelData.ssid !== undefined, "submit: no network")
                root.connectTo(wifiNet.modelData.ssid, pwInput.text, idInput.text)
                netRow.pendingConnect = false
                console.assert(!netRow.pendingConnect, "submit: the password stays asked for", wifiNet.modelData.ssid)
              }

              function activate() {
                console.assert(wifiNet.modelData.ssid !== undefined, "activate: no network")
                if (forgetArm.armed) {
                  forgetArm.press(false, forgetArm.target)
                  return
                }
                if (wifiNet.modelData.active) return
                // open or saved: the profile's own secret; a wrong one fails into connectError, then the field shows
                if (!wifiNet.modelData.secure || (wifiNet.modelData.known && !netRow.pendingConnect && !netRow.connectFailed)) {
                  root.connectTo(wifiNet.modelData.ssid, "")
                  return
                }
                console.assert(wifiNet.modelData.secure,
                  "activate: asks an open network's password", wifiNet.modelData.ssid)
                netRow.pendingConnect = !netRow.pendingConnect
                if (netRow.pendingConnect) Qt.callLater(wifiNet.modelData.enterprise ? idInput.forceActiveFocus : pwInput.forceActiveFocus)
              }

              Button {
                id: netForget
                visible: wifiNet.modelData.known
                variant: "icon"
                iconText: "\u{f0156}"
                tooltipText: "Forget"
                onClicked: if (netRow.confirming) netRow.activate(); else netRow.askForget()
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
          visible: text !== ""
          width: content.width
          wrapMode: Text.Wrap
          text: root.connectError || root.forgetError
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
            // not the row's own busy: its spinner would hide which step runs
            readonly property bool changing: modelData.pairing || deviceState === BluetoothDeviceState.Connecting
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
              if (changing) return
              if (modelData.connected) modelData.disconnect()
              else if (modelData.paired) modelData.connect()
              else root.btPair(modelData)
            }
            onSecondaryActivated: forget()

            function forget() {
              console.assert(!!modelData, "forget: no device")
              console.assert(!!root.btAdapter, "forget: a device without an adapter", modelData)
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
      // always in its place: where there is nothing to switch (home, no network) it says so
      SwitchRow {
        readonly property var status: root.toggles["trust-network"] || null
        enabled: status !== null && status.available
        on: root.toggleOn("trust-network") || (status !== null && status.text === "home")
        label: root.toggleLabel("trust-network", "Trusted network")
        trailing: status !== null && !status.available ? status.text : ""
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

      // one chip per radio, lit while it is on; a radio the machine lacks has none. Wi-Fi keeps its casing (AGENTS.md),
      // so the row of radios keeps theirs alike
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
        visible: root.details.connected && !root.onEthernet
        label: "Share Wi-Fi (QR)"
        glyph: "\u{f0432}"
        onActivated: root.summon("panel.wifiqr", JSON.stringify({ iface: root.details.device }))
      }
    }
  }
}
