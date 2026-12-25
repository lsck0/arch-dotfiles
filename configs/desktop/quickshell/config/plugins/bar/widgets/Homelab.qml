pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "homelab"
  barPriority: 30
  hoverPanel: true
  hoverFill: true
  panelPinOnClick: false

  property bool received: false
  property bool ok: false
  property string error: ""
  property bool absent: false
  // when the last good answer came: an unreachable lab keeps showing it under its age
  property real updatedMs: 0
  // the last good homelab-status.nu answer
  property var lab: ({
    links: { homepage: "", dashboard: "", alerts: "", proxmox: "", nas: "" },
    services: [], alerts: [], minecraft: [], host: {}, storage: {}, traffic: {}, clients: {}
  })

  readonly property var monitored: lab.services.filter(function(s) { return s.up === true || s.up === false })
  readonly property var downServices: monitored.filter(function(s) { return !s.up && !s.onDemand })
  readonly property int upCount: monitored.filter(function(s) { return s.up }).length
  readonly property int asleepCount: monitored.filter(function(s) { return !s.up && s.onDemand }).length
  readonly property var mcServers: lab.minecraft || []
  // a sleeping server is a count, not a row; one that failed to start keeps its row
  readonly property var mcAwake: mcServers.filter(function (s) { return s.phase !== "sleeping" || s.startFailures > 0 })
  readonly property int mcAsleep: mcServers.length - mcAwake.length
  readonly property int mcFailingCount: mcServers.filter(function(s) { return s.startFailures > 0 }).length
  readonly property int mcPlayers: mcServers.reduce(function(sum, s) { return s.phase === "running" ? sum + s.players : sum }, 0)
  readonly property real tpsUrgentBelow: 15
  readonly property real tpsWarnBelow: 19.5
  readonly property int problemCount: lab.alerts.length + downServices.length + mcFailingCount
  readonly property bool memKnown: (Number(lab.host.memTotalGb) || 0) > 0
  readonly property real memFraction: memKnown ? (Number(lab.host.memUsedGb) || 0) / Number(lab.host.memTotalGb) : 0
  readonly property bool nasKnown: (Number(lab.storage.nasTotalGb) || 0) > 0
  readonly property real nasFreeFraction: nasKnown
    ? Math.min(1, (Number(lab.storage.nasFreeGb) || 0) / Number(lab.storage.nasTotalGb)) : 0
  readonly property real nasFreeAlertBelow: 0.1
  // alerts and client lists past this many rows wait behind an expand row
  readonly property int rowsShownMax: 3
  property bool alertsShowAll: false
  property bool clientsShowAll: false
  readonly property var alertsShown: alertsShowAll ? lab.alerts : lab.alerts.slice(0, rowsShownMax)
  readonly property int clientRowsMax: Math.max((lab.clients.countries || []).length, (lab.clients.agents || []).length,
    (lab.clients.hosts || []).length, (lab.clients.traffic || []).length)
  readonly property int backupStaleAfterMin: 26 * 60
  readonly property bool backupStale: !known(lab.storage.backupAgeMin) || lab.storage.backupAgeMin > backupStaleAfterMin

  // web links only: the urls come over the network, and xdg-open would hand any other scheme to its handler
  function open(url) {
    if (!/^https?:\/\//.test(String(url))) return
    console.assert(typeof url === "string", "open: takes a link's text, not", url)
    console.assert(!url.startsWith("-"), "open: xdg-open reads an option", url)
    Quickshell.execDetached(["uwsm-app", "--", "xdg-open", url])
    root.closePanel()
  }

  // a reading the lab did not give is null or left out
  function known(value) {
    console.assert(typeof value !== "function", "known: takes a reading, not what reads it")
    console.assert(!Array.isArray(value), "known: takes one reading, not", value)
    return value !== null && value !== undefined
  }

  function num(value, suffix) {
    console.assert(suffix === undefined || typeof suffix === "string", "num: a unit that is no text", suffix)
    console.assert(typeof value !== "object" || value === null, "num: takes one reading, not", value)
    return known(value) ? value + (suffix || "") : "--"
  }

  function sizeOf(usedGib, totalGib) {
    console.assert(typeof usedGib !== "string", "sizeOf: a used size that is text", usedGib)
    console.assert(typeof totalGib !== "string", "sizeOf: a total size that is text", totalGib)
    return (Number(totalGib) || 0) > 0 ? Util.bytesOf((Number(usedGib) || 0) * Util.bytesPerGib, totalGib * Util.bytesPerGib) : "--"
  }

  visible: !root.absent
  implicitWidth: root.absent ? 0 : trigger.implicitWidth + Style.bar.itemPaddingX * 2

  // the closed panel feeds only the bar's problem count; away, a short poll catches a home link or the vpn coming up
  readonly property bool away: root.error === "away"
  // a lab.json the helper cannot read (a schema bump, a parse fault) shows as an error; only a missing one hides
  readonly property bool labFault: root.error.startsWith("lab.json")
  // away, the vpn's state decides whether the widget shows, so it is read then and not only with the panel open
  onAwayChanged: if (away) vpnProc.run()
  readonly property int awayIntervalS: 30
  readonly property int hiddenIntervalS: away ? awayIntervalS : Power.onBattery ? 900 : 300
  readonly property int statusRestartDelayMs: 5 * 1000

  // when the last clients breakdown came: a new helper reuses it until it is due, so an open does not rerun loki
  property double clientsMs: 0

  function restartStatus() {
    console.assert(root.clientsMs >= 0, "restartStatus: the clients are older than time", root.clientsMs)
    console.assert(root.hiddenIntervalS >= root.awayIntervalS,
      "restartStatus: a closed panel polls too often", root.hiddenIntervalS)
    statusProc.running = false
    var clientsAgeS = Math.round((Date.now() - root.clientsMs) / 1000)
    statusProc.command = [Paths.barWidget("homelab-status.nu")].concat(panel.visible
      ? ["30", "--clients", "--clients-age-s", String(clientsAgeS)] : [String(root.hiddenIntervalS)])
    statusProc.run()
  }

  onHiddenIntervalSChanged: if (root.error !== "source" && !panel.visible) restartStatus()
  Component.onCompleted: restartStatus()

  JsonProcess {
    id: statusProc
    streaming: true
    // the helper loops forever: an exit is a crash, restarted after a pause so a crash loop stays cheap
    onRunningChanged: if (!running) statusRestart.restart()
    onParsed: function(s) {
      root.received = true
      root.ok = s.ok === true
      root.error = s.error || ""
      // hide on a missing checkout, and away unless the vpn can connect; polling goes on so the widget comes back
      root.absent = root.error === "source" || (root.away && !root.vpnOffered)
      if (!root.ok) return
      // the closed panel's poll carries no clients: the last ones stay for the next open
      if (s.clients === undefined) s.clients = root.lab.clients
      else root.clientsMs = Date.now()
      root.lab = s
      root.updatedMs = Date.now()
    }
  }

  Timer {
    id: statusRestart
    interval: root.statusRestartDelayMs
    onTriggered: if (!statusProc.running) statusProc.run()
  }

  Connections {
    target: panel

    function onVisibleChanged() {
      root.alertsShowAll = false
      root.clientsShowAll = false
      if (root.absent) return
      console.assert(!root.absent, "onVisibleChanged: polls for a widget that is away", root.error)
      root.restartStatus()
      if (!panel.visible) return
      console.assert(panel.visible, "onVisibleChanged: reads the vpn for a closed panel")
      vpnProc.run()
      trustProc.run()
    }
  }

  // the devices offload lets in without asking (offload trust), read while the panel shows; a row revokes its device
  property var offloadTrusted: []

  JsonProcess {
    id: trustProc
    command: [Paths.bin("offload"), "trust", "--json"]
    onParsed: function(data) { root.offloadTrusted = Array.isArray(data) ? data : [] }
  }

  // toggle-vpn.nu's record: "Connect homelab VPN" only where the vpn exists and is down, read while the panel shows
  property var vpn: ({ available: false, state: "off" })
  readonly property bool vpnUp: vpn.available === true && vpn.state === "on"
  readonly property bool vpnOffered: vpn.available === true && vpn.state === "off"

  JsonProcess {
    id: vpnProc
    command: [Paths.toggle("toggle-vpn.nu"), "get", "--json"]
    onParsed: function(data) {
      if (data) root.vpn = data
      if (root.error !== "source") root.absent = root.away && !root.vpnOffered
    }
  }

  Connections {
    target: ToggleEvents

    function onChanged(script) {
      console.assert(typeof script === "string", "onChanged: takes a script's file name, not", script)
      console.assert(vpnProc.command[0].endsWith("/toggle-vpn.nu"),
        "onChanged: listens for another script than it reads", vpnProc.command)
      if (script !== "toggle-vpn.nu") return
      // wg0 came or went: the closed panel's next poll may be minutes off
      if (root.error !== "source") root.restartStatus()
      if (panel.visible || root.away) vpnProc.run()
    }
  }

  BarTrigger {
    id: trigger
    glyph: root.ok || !root.received ? "\u{f048d}" : "\u{f048e}"
    glyphColor: root.ok && root.problemCount > 0 ? Colors.urgent : Colors.textDim
    glyphGlow: root.ok && root.problemCount > 0
    glowColor: Colors.urgent

    Label {
      anchors.verticalCenter: parent.verticalCenter
      visible: root.ok && root.problemCount > 0
      text: root.problemCount
      color: Colors.urgentText
      layer.enabled: Style.fx.glow > 0
      layer.effect: Glow { shadowColor: Colors.urgent }
    }

    Label {
      anchors.verticalCenter: parent.verticalCenter
      visible: root.ok && root.mcPlayers > 0
      text: "\u{f0373}"   // md-minecraft
      color: Colors.textDim
      icon: true
      font.pixelSize: Style.font.icon
    }

    Label {
      anchors.verticalCenter: parent.verticalCenter
      visible: root.ok && root.mcPlayers > 0
      text: root.mcPlayers
      color: Colors.bar.text
    }
  }

  MouseArea {
    anchors.fill: parent
    cursorShape: Qt.PointingHandCursor
    onClicked: root.open(root.lab.links.homepage)
  }

  component LinkStat: StatRow {
    property string url: ""
    property bool alert: false
    valueColor: alert ? Colors.urgentText : Colors.menu.text
    clickable: url !== ""
    onActivated: root.open(url)
  }

  component ClientList: Column {
    id: list
    property string title: ""
    property string suffix: ""
    property var rows: []

    PanelSubHeader {
      text: list.title
      suffix: list.suffix
      elide: Text.ElideRight
      width: list.width
      bottomPadding: Style.spacing.xxs
    }

    Repeater {
      model: root.clientsShowAll ? list.rows : list.rows.slice(0, root.rowsShownMax)
      delegate: Item {
        id: entry
        required property var modelData
        width: list.width
        implicitHeight: entryName.implicitHeight + Style.spacing.xxs

        Rectangle {
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          height: parent.height
          width: parent.width * Math.max(0, Math.min(100, entry.modelData.pct || 0)) / 100
          color: Util.alpha(Colors.accent, Style.tintFillAlpha)
        }
        Label {
          id: entryName
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          width: parent.width - entryCount.implicitWidth - Style.spacing.xs
          text: entry.modelData.name
          elide: Text.ElideRight
          color: Colors.menu.text
          caption: true
        }
        Label {
          id: entryCount
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          text: entry.modelData.count
          color: Colors.menu.text
          caption: true
        }
      }
    }
  }

  component ServiceGroup: Column {
    id: groupBox
    property string title: ""
    property string group: ""
    readonly property var members: root.lab.services.filter(function(s) { return s.group === groupBox.group })
    width: parent.width
    visible: members.length > 0
    spacing: Style.spacing.xs

    PanelSubHeader { text: groupBox.title }

    Grid {
      id: serviceGrid
      width: parent.width
      columns: 3
      columnSpacing: Style.spacing.sm

      Repeater {
        model: groupBox.members
        delegate: Item {
          id: tile
          required property var modelData
          readonly property bool asleep: modelData.up === false && modelData.onDemand
          readonly property bool down: modelData.up === false && !modelData.onDemand
          // a link with no health check (cloudflare, a vendor page): no claim either way
          readonly property bool unknown: modelData.up !== true && modelData.up !== false
          activeFocusOnTab: !!modelData.url
          Keys.onReturnPressed: root.open(tile.modelData.url)
          Keys.onEnterPressed: root.open(tile.modelData.url)
          Keys.onSpacePressed: root.open(tile.modelData.url)
          width: (serviceGrid.width - serviceGrid.columnSpacing * (serviceGrid.columns - 1)) / serviceGrid.columns
          height: tileName.implicitHeight + Style.spacing.xs * 2

          RowHighlight {
            owner: tile
            clickable: !!tile.modelData.url
            rightMargin: 0
            onClicked: root.open(tile.modelData.url)
          }
          Row {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.spacing.xs

            Label {
              anchors.verticalCenter: parent.verticalCenter
              // up, asleep and down differ by mark, not only by colour
              text: tile.down ? "x" : tile.asleep ? "o" : tile.unknown ? "-" : "*"
              color: tile.down ? Colors.urgentText : tile.asleep || tile.unknown ? Colors.textDim : Colors.menu.text
            }
            Label {
              id: tileName
              anchors.verticalCenter: parent.verticalCenter
              width: tile.width - Style.spacing.xs - Style.font.body
              text: tile.modelData.name
              elide: Text.ElideRight
              color: tile.down ? Colors.urgentText : tile.asleep ? Colors.textDim : Colors.menu.text
            }
          }
        }
      }
    }
  }

  component GaugeRow: MetricRow {
    property bool alert: false
    property string url: ""
    valueBeside: true
    tint: alert ? Colors.urgent : Colors.menu.text
    clickable: url !== ""
    onActivated: root.open(url)
  }

  HoverPanel {
    id: panel
    anchorWidget: root
    title: "Homelab"
    implicitWidth: Style.panelWidth.wide

    Column {
      width: parent.width
      spacing: Style.spacing.sm

      LinkStat {
        visible: !root.ok
        label: "Status"
        value: !root.received ? "connecting" : root.error === "source" ? "no homelab checkout"
          : root.labFault ? root.error : root.vpnUp ? "vpn up :: lab unreachable" : "unreachable"
        alert: root.received
      }

      LinkStat {
        visible: !root.ok && root.updatedMs > 0
        label: "Last answer"
        value: Qt.formatDateTime(new Date(root.updatedMs), Util.dayFormat + " " + Util.timeFormat)
      }

      PanelSeparator { visible: vpnRow.visible }

      PanelRow {
        id: vpnRow
        width: parent.width
        visible: root.received && !root.ok && root.error !== "source" && !root.labFault && root.vpnOffered
        glyph: "\u{f0582}"   // md-vpn
        label: "Connect homelab VPN"

        onActivated: {
          Quickshell.execDetached([Paths.toggle("toggle-vpn.nu"), "on"])
          root.closePanel()
        }
      }

      PanelSeparator { visible: !root.ok && root.updatedMs > 0 }

      Column {
        width: parent.width
        visible: root.updatedMs > 0
        spacing: Style.spacing.sm

        Column {
          width: parent.width
          visible: root.lab.alerts.length > 0
          spacing: Style.spacing.xxs

          PanelSectionHeader { text: "Alerts"; foreground: Colors.urgent }

          Repeater {
            model: root.alertsShown
            delegate: LinkStat {
              required property var modelData
              compact: true
              label: modelData.target || modelData.name
              value: modelData.target ? modelData.name : ""
              note: Util.ago(modelData.minutes)
              url: root.lab.links.alerts
              alert: true
            }
          }

          PanelRow {
            visible: root.alertsShown.length < root.lab.alerts.length
            width: parent.width
            label: "All alerts"
            trailing: "+" + (root.lab.alerts.length - root.alertsShown.length)
            onActivated: root.alertsShowAll = true
          }

          PanelSeparator {}
        }

        PanelSectionHeader {
          text: "Host"
          suffix: root.known(root.lab.host.uptimeH) ? ":: up " + Util.span(root.lab.host.uptimeH * 60) : ""
        }

        GaugeRow {
          label: "CPU"
          value: root.num(root.lab.host.cpuPct, "%")
          note: root.num(root.lab.host.tempC, "\u00b0C")
          fraction: (Number(root.lab.host.cpuPct) || 0) / 100
          // the System widget's load ramp, so a busy lab reads like a busy desktop
          tint: Util.level(Number(root.lab.host.cpuPct) || 0, Util.loadThresholds)
          url: root.lab.links.proxmox
        }

        GaugeRow {
          label: "Memory"
          value: root.memKnown ? Math.round(root.memFraction * 100) + "%" : "--"
          note: root.sizeOf(root.lab.host.memUsedGb, root.lab.host.memTotalGb)
          fraction: root.memFraction
          tint: Util.level(root.memFraction * 100, Util.loadThresholds)
          url: root.lab.links.proxmox
        }

        PanelSeparator {}
        PanelSectionHeader { text: "Storage" }

        GaugeRow {
          label: "NAS free"
          value: root.sizeOf(root.lab.storage.nasFreeGb, root.lab.storage.nasTotalGb)
          fraction: root.nasFreeFraction
          alert: root.nasKnown && root.nasFreeFraction < root.nasFreeAlertBelow
          url: root.lab.links.nas
        }

        GaugeRow {
          label: "Disks OK"
          value: root.num(root.lab.storage.disksHealthy) + "/" + root.num(root.lab.storage.disksTotal)
          fraction: (Number(root.lab.storage.disksTotal) || 0) > 0
            ? (Number(root.lab.storage.disksHealthy) || 0) / Number(root.lab.storage.disksTotal) : 0
          note: root.known(root.lab.storage.nvmeWearPct) ? "NVMe wear " + root.lab.storage.nvmeWearPct + "%" : ""
          alert: root.lab.storage.disksHealthy < root.lab.storage.disksTotal
          url: root.lab.links.dashboard
        }

        LinkStat {
          label: "Last backup"
          value: root.known(root.lab.storage.backupAgeMin) ? Util.ago(root.lab.storage.backupAgeMin) : "never"
          alert: root.backupStale
          url: root.lab.links.nas
        }

        PanelSeparator {}
        PanelSectionHeader { text: "Traffic" }

        LinkStat {
          label: "Internal / public"
          value: root.num(root.lab.traffic.internalRps) + " / " + root.num(root.lab.traffic.externalRps, " req/s")
          url: root.lab.links.dashboard
        }

        LinkStat {
          label: "Server errors"
          value: root.num(root.lab.traffic.errorRps, " req/s")
          alert: root.lab.traffic.errorRps > 0
          url: root.lab.links.dashboard
        }

        Column {
          width: parent.width
          visible: (root.lab.clients.countries || []).length > 0
          spacing: Style.spacing.sm

          Grid {
            id: clientGrid
            width: parent.width
            columns: 4
            columnSpacing: Style.spacing.sm
            readonly property real cellWidth:
              (width - columnSpacing * (columns - 1)) / columns

            ClientList {
              width: clientGrid.cellWidth
              title: "From"
              suffix: root.lab.clients.window ? ":: " + root.lab.clients.window : ""
              rows: root.lab.clients.countries || []
            }
            ClientList { width: clientGrid.cellWidth; title: "Clients"; rows: root.lab.clients.agents || [] }
            ClientList { width: clientGrid.cellWidth; title: "Asking for"; rows: root.lab.clients.hosts || [] }
            ClientList { width: clientGrid.cellWidth; title: "How it went"; rows: root.lab.clients.traffic || [] }
          }

          PanelRow {
            visible: !root.clientsShowAll && root.clientRowsMax > root.rowsShownMax
            width: parent.width
            label: "All clients"
            trailing: "+" + (root.clientRowsMax - root.rowsShownMax)
            onActivated: root.clientsShowAll = true
          }
        }

        Column {
          width: parent.width
          visible: root.mcServers.length > 0
          spacing: Style.spacing.sm

          PanelSeparator {}
          PanelSectionHeader { text: "Minecraft" }

          Repeater {
            model: root.mcAwake
            delegate: Item {
              id: server
              required property var modelData
              readonly property bool running: modelData.phase === "running"
              readonly property bool asleep: modelData.phase === "sleeping"
              readonly property bool failing: modelData.startFailures > 0
              readonly property bool measured: root.known(modelData.tps)
              width: parent ? parent.width : 0
              implicitHeight: serverName.implicitHeight + Style.spacing.xxs * 2

              Label {
                id: serverName
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(implicitWidth, parent.width - readings.implicitWidth - Style.spacing.md)
                text: server.modelData.name
                color: server.asleep && !server.failing ? Colors.textDim : Colors.menu.text
                elide: Text.ElideRight
                caption: true
              }
              Row {
                id: readings
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.spacing.sm

                component Reading: Label {
                  color: Colors.menu.text
                  caption: true
                  font.features: { "tnum": 1 }
                }

                Reading { visible: server.failing; text: "start failed"; color: Colors.urgentText }
                Reading { text: server.modelData.phase; color: server.running ? Colors.menu.text : Colors.textDim }
                Reading {
                  visible: server.running || server.modelData.players > 0
                  text: server.modelData.players + (server.modelData.players === 1 ? " player" : " players")
                }
                Reading {
                  visible: server.measured
                  text: server.measured ? server.modelData.tps.toFixed(1) + " tps" : ""
                  color: !server.measured ? Colors.menu.text
                    : server.modelData.tps < root.tpsUrgentBelow ? Colors.urgentText
                    : server.modelData.tps < root.tpsWarnBelow ? Colors.warnText : Colors.menu.text
                }
                Reading {
                  visible: (Number(server.modelData.memLimitBytes) || 0) > 0
                  text: visible ? Util.bytesOf(server.modelData.memUsedBytes, server.modelData.memLimitBytes) : ""
                  color: Colors.textDim
                }
              }
            }
          }

          Label {
            visible: root.mcAsleep > 0
            text: root.mcAsleep + " sleeping"
            dim: true
            caption: true
          }
        }

        PanelSeparator {}

        PanelSectionHeader {
          text: "Services"
          suffix: ":: " + root.upCount + "/" + root.monitored.length + " up"
            + (root.asleepCount > 0 ? ", " + root.asleepCount + " asleep" : "")
        }

        LinkStat {
          visible: root.downServices.length > 0
          label: "Down"
          value: root.downServices.map(function(s) { return s.name }).join(", ")
          alert: true
          url: root.lab.links.homepage
        }

        ServiceGroup { title: "Infra"; group: "infra" }
        ServiceGroup { title: "Internal"; group: "internal" }
        ServiceGroup { title: "External"; group: "external" }
        ServiceGroup { title: "Apps"; group: "apps" }
      }

      Column {
        width: parent.width
        visible: root.offloadTrusted.length > 0
        spacing: Style.spacing.sm

        PanelSeparator {}
        PanelSectionHeader { text: "Offload"; suffix: ":: trusted" }

        Repeater {
          id: trustedRows
          model: root.offloadTrusted
          delegate: PanelRow {
            required property var modelData
            width: parent.width
            label: modelData.device
            trailing: "Revoke"
            confirm: true
            onActivated: {
              Quickshell.execDetached([Paths.bin("offload"), "trust", "revoke", modelData.device])
              root.offloadTrusted = root.offloadTrusted.filter(function(d) { return d.device !== modelData.device })
            }
          }
        }

        KeyHints {
          width: parent.width
          visible: {
            for (let i = 0; i < trustedRows.count; i++) if ((trustedRows.itemAt(i) as PanelRow)?.armed) return true
            return false
          }
          hints: [["Y/ENTER", "revoke"], ["N/ESC", "keep"]]
        }
      }
    }
  }
}
