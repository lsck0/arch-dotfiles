pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "system"
  barPriority: 90
  hoverPanel: true
  hoverFill: true
  hoverCursor: Qt.ArrowCursor

  // one system-stats.nu line; a key it leaves out or null takes the value here
  readonly property var statsEmpty: ({
    "cpuName": "", "cpuCores": 0, "gpuName": "", "gpuVendor": "", "cpu": 0, "freqMhz": 0, "tempC": 0,
    "memUsedGb": 0, "memTotalGb": 0, "memType": "", "memSpeedMts": 0, "memChannels": 0, "gpuPct": null,
    "gpuFreqMhz": 0, "gpuTempC": null, "powerW": null, "cpuPowerW": null, "gpuPowerW": null, "energyKwh": 0,
    "vramUsedMb": null, "vramTotalMb": null, "top": null
  })
  property var stats: statsEmpty
  // no sample yet: the readings show "--", not the zeros of statsEmpty
  property bool statsReceived: false
  readonly property real memPct: stats.memTotalGb > 0 ? stats.memUsedGb / stats.memTotalGb * 100 : 0
  readonly property bool hasGpuPct: stats.gpuPct !== null
  readonly property bool hasVram: stats.gpuVendor !== "intel" && stats.vramTotalMb > 0
  readonly property real vramPct: hasVram ? stats.vramUsedMb / stats.vramTotalMb * 100 : 0
  readonly property real pricePerKwh: Prefs.electricityPricePerKwh
  property var cpuHist: []
  property var gpuHist: []
  property var memHist: []
  property var tempHist: []
  property var vramHist: []
  // the bar sparkline's floor: an idle desktop's few percent stay flat instead of filling the range
  readonly property real cpuSparkFloor: 25
  readonly property var tempThresholds: [60, 75, 85]
  // a low battery reads warn, a critical one urgent, in the bar and the panel alike; the tint brings its " !"
  readonly property color batteryTint: Battery.level === "critical" ? Colors.urgentText
    : Battery.level === "low" ? Colors.warnText : Colors.menu.text
  readonly property string batteryValue: Battery.percent + "%"

  readonly property int statsIntervalS: Battery.onBattery ? 15 : 5
  // top lists only while the panel shows and topLingerMs after, so hovering in and out does not respawn system-stats.nu
  readonly property int topLingerMs: 30000
  property bool topWanted: false

  // with the new arguments at once: quickshell starts a Process again when its old one has exited
  onTopWantedChanged: {
    statsProc.running = false
    statsProc.running = true
  }

  // the board's memory as one line: size, type, speed and channels
  readonly property string memSpec: stats.memTotalGb > 0 ? [stats.memTotalGb.toFixed(0) + "G", stats.memType,
    stats.memSpeedMts > 0 ? stats.memSpeedMts + " MT/s" : "", stats.memChannels > 0 ? stats.memChannels + "-CH" : ""]
    .filter(function(v) { return v }).join(" :: ") : ""
  // system-stats.nu's TOP_COUNT: the rows the top lists hold their place with until the first --top sample
  readonly property int topCount: 2
  readonly property var topPending: Array(topCount).fill({ name: "--", pct: null })

  function reading(value, unit) {
    console.assert(value !== undefined, "reading: a field system-stats.nu does not have", unit)
    console.assert(typeof unit === "string", "reading: a unit that is no text", unit)
    return statsReceived ? value + unit : "--"
  }

  function memText(usedGib, totalGib) {
    console.assert(usedGib !== undefined, "memText: a field system-stats.nu does not have", totalGib)
    console.assert(totalGib !== undefined, "memText: a field system-stats.nu does not have", usedGib)
    return statsReceived ? Util.bytesOf(usedGib * Util.bytesPerGib, totalGib * Util.bytesPerGib) : "--"
  }

  function ghz(mhz) {
    console.assert(mhz !== undefined, "ghz: a field system-stats.nu does not have")
    console.assert(typeof mhz !== "string", "ghz: a clock that is text", mhz)
    return (mhz / 1000).toFixed(1) + " GHz"
  }

  function critLoad(pct) {
    console.assert(pct !== undefined, "critLoad: a field system-stats.nu does not have")
    console.assert(Util.loadThresholds[2] < 100, "critLoad: a full load never reads urgent", Util.loadThresholds)
    return Util.level(pct, Util.loadThresholds)
  }

  function critTemp(t) {
    console.assert(t !== undefined, "critTemp: a field system-stats.nu does not have")
    console.assert(tempThresholds[0] > 0, "critTemp: a frozen chip reads warm", tempThresholds)
    return Util.level(t, tempThresholds)
  }

  // the bar rests on cpu and temperature; memory, gpu and vram join it only past their warning, the panel holds them all
  function loadWarns(pct) {
    console.assert(pct !== undefined, "loadWarns: a field system-stats.nu does not have")
    console.assert(Util.loadThresholds[1] > Util.loadThresholds[0],
      "loadWarns: warns below the first level", Util.loadThresholds)
    return statsReceived && pct >= Util.loadThresholds[1]
  }

  implicitWidth: label.implicitWidth + Style.bar.itemPaddingX * 2

  onStatsIntervalSChanged: {
    statsProc.running = false
    statsRestart.restart()
  }

  // an exit before any line doubles the pause up to statsRestartMaxMs, so a helper failing at start does not spin
  readonly property int statsRestartMs: 1000
  readonly property int statsRestartMaxMs: 5 * 60 * 1000
  property int statsFailures: 0
  // a stop by the bar (a new interval) or by Process (a new command, the panel's --top) ends the helper by SIGTERM
  readonly property int statsStopCode: 15

  Timer {
    id: statsRestart
    interval: Math.min(root.statsRestartMaxMs, root.statsRestartMs * Math.pow(2, Math.max(0, root.statsFailures - 1)))
    onTriggered: if (!statsProc.running) statsProc.running = true
  }

  Timer {
    id: topLinger
    interval: root.topLingerMs
    onTriggered: root.topWanted = false
  }

  Process {
    id: statsProc
    running: true
    command: [Paths.barWidget("system-stats.nu"), String(root.statsIntervalS), "--screen", root.bar ? root.bar.ipcScreenName : ""]
      .concat(root.topWanted ? ["--top"] : [])
    onExited: function(exitCode) {
      if (exitCode !== root.statsStopCode) {
        if (exitCode !== 0) console.warn("system-stats.nu exited " + exitCode)
        root.statsFailures++
      }
      statsRestart.restart()
    }

    Component.onDestruction: {
      statsRestart.stop()
      running = false
    }

    stdout: SplitParser {
      onRead: function(line) {
        let s
        try { s = JSON.parse(line) } catch (e) { console.warn("system-stats.nu: " + e + ": " + line); return }
        root.statsFailures = 0
        for (const key in root.statsEmpty) s[key] = s[key] ?? root.statsEmpty[key]
        root.stats = s
        root.statsReceived = true
        root.cpuHist = Util.historyPush(root.cpuHist, s.cpu)
        root.gpuHist = Util.historyPush(root.gpuHist, s.gpuPct || 0)
        root.memHist = Util.historyPush(root.memHist, root.memPct)
        root.tempHist = Util.historyPush(root.tempHist, s.tempC)
        root.vramHist = Util.historyPush(root.vramHist, root.vramPct)
      }
    }
    stderr: SplitParser {
      onRead: function(line) { if (line) console.warn("system-stats.nu: " + line) }
    }
  }

  Row {
    id: label
    anchors.centerIn: parent
    spacing: Style.spacing.sm

    Sparkline {
      pulsing: false
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(40)
      height: Style.space(14)
      values: root.cpuHist
      maxValue: Math.max(root.cpuSparkFloor, ...root.cpuHist)
    }

    Stat {
      glyph: "\u{f035b}"
      widest: "99%"
      value: root.reading(root.stats.cpu, "%")
    }

    // temperature and a low battery carry their panel tint in the bar too
    Stat {
      glyph: "\u{f050f}"
      // with the mark a warm reading takes, so crossing the threshold moves nothing
      widest: "99\u00b0C !"
      value: root.reading(root.stats.tempC, "\u00b0C")
      tint: root.statsReceived ? root.critTemp(root.stats.tempC) : Colors.bar.text
    }

    Stat {
      visible: root.loadWarns(root.memPct)
      glyph: "\u{efc5}"
      widest: root.memText(root.stats.memTotalGb, root.stats.memTotalGb)
      value: root.memText(root.stats.memUsedGb, root.stats.memTotalGb)
      tint: root.critLoad(root.memPct)
    }

    Stat {
      visible: root.hasGpuPct && root.loadWarns(root.stats.gpuPct)
      glyph: "\u{f08ae}"
      widest: "99%"
      value: root.stats.gpuPct + "%"
      tint: root.critLoad(root.stats.gpuPct)
    }

    Stat {
      visible: root.hasVram && root.loadWarns(root.vramPct)
      glyph: "\u{f061a}"
      widest: Util.bytesOf(root.stats.vramTotalMb * Util.bytesPerMib, root.stats.vramTotalMb * Util.bytesPerMib)
      value: Util.bytesOf(root.stats.vramUsedMb * Util.bytesPerMib, root.stats.vramTotalMb * Util.bytesPerMib)
      tint: root.critLoad(root.vramPct)
    }

    Stat {
      visible: Battery.present
      glyph: Battery.icon
      widest: "99%"
      value: root.batteryValue
      tint: Battery.level !== "" ? root.batteryTint : Colors.bar.text
    }
  }

  HoverPanel {
    id: panel
    anchorWidget: root
    title: "System"
    implicitWidth: Style.panelWidth.normal

    onVisibleChanged: {
      if (!visible) return topLinger.restart()
      topLinger.stop()
      root.topWanted = true
    }

    Column {
      id: content
      width: parent.width
      spacing: Style.spacing.sm

      Column {
        width: parent.width
        spacing: Style.spacing.xs

        Meter {
          label: "CPU"
          history: root.cpuHist
          fraction: root.stats.cpu / 100
          tint: root.critLoad(root.stats.cpu)
          value: root.reading(root.stats.cpu, "%")
          note: root.statsReceived ? root.ghz(root.stats.freqMhz) : ""
        }

        Meter {
          label: "Temp"
          history: root.tempHist
          fraction: root.stats.tempC / 100
          tint: root.critTemp(root.stats.tempC)
          value: root.reading(root.stats.tempC, "\u00b0C")
        }

        Meter {
          label: "Mem"
          history: root.memHist
          fraction: root.memPct / 100
          tint: root.critLoad(root.memPct)
          value: root.reading(Math.round(root.memPct), "%")
          note: root.statsReceived ? root.memText(root.stats.memUsedGb, root.stats.memTotalGb) : ""
        }

        Meter {
          visible: root.hasGpuPct
          label: "GPU"
          history: root.gpuHist
          fraction: root.stats.gpuPct / 100
          tint: root.critLoad(root.stats.gpuPct)
          value: root.stats.gpuPct + "%"
          note: root.stats.gpuFreqMhz > 0 ? root.ghz(root.stats.gpuFreqMhz) : ""
        }

        Meter {
          visible: root.hasVram
          label: "VRAM"
          history: root.vramHist
          fraction: root.vramPct / 100
          tint: root.critLoad(root.vramPct)
          value: Math.round(root.vramPct) + "%"
          note: Util.bytesOf(root.stats.vramUsedMb * Util.bytesPerMib, root.stats.vramTotalMb * Util.bytesPerMib)
        }
      }

      PanelSeparator {}

      PanelSectionHeader { text: "Hardware" }

      HardwareLine {
        visible: root.stats.cpuName.length > 0
        text: root.stats.cpuName + (root.stats.cpuCores > 0 ? " (" + root.stats.cpuCores + " threads)" : "")
      }

      HardwareLine {
        visible: root.stats.gpuName.length > 0
        text: root.stats.gpuName + (root.stats.gpuVendor === "intel" ? " (shared memory)" : "")
      }

      HardwareLine {
        visible: root.memSpec.length > 0
        text: root.memSpec
      }

      Grid {
        width: parent.width
        columns: 2
        spacing: Style.spacing.sm

        // the clocks, the cpu temperature, memory and vram are in the meters above; these are what they leave out
        HudStat {
          visible: !root.hasGpuPct && root.stats.gpuFreqMhz > 0
          label: "GPU clock"
          value: root.ghz(root.stats.gpuFreqMhz)
        }

        HudStat {
          visible: root.stats.gpuTempC !== null
          label: "GPU temp"
          value: root.stats.gpuTempC + "\u00b0C"
          tint: root.critTemp(root.stats.gpuTempC)
        }

        HudStat {
          visible: root.stats.cpuPowerW !== null
          label: "CPU power"
          value: Math.round(root.stats.cpuPowerW) + " W"
        }

        HudStat {
          visible: root.stats.gpuPowerW !== null
          label: "GPU power"
          value: Math.round(root.stats.gpuPowerW) + " W"
        }

        HudStat {
          visible: root.stats.powerW !== null
          label: "Power (est.)"
          value: Math.round(root.stats.powerW) + " W"
          note: (root.stats.powerW / 1000 * root.pricePerKwh * 100).toFixed(1) + " ct/h"
        }

        HudStat {
          visible: root.stats.powerW !== null
          label: "Since login"
          value: root.stats.energyKwh.toFixed(3) + " kWh"
          note: (root.stats.energyKwh * root.pricePerKwh).toFixed(2) + " \u20ac"
        }
      }

      Column {
        visible: Battery.present
        width: parent.width
        spacing: Style.spacing.sm

        PanelSeparator {}
        PanelSectionHeader { text: "Battery" }

        Grid {
          width: parent.width
          columns: 2
          spacing: Style.spacing.sm

          HudStat {
            label: "Charge"
            value: root.batteryValue
            note: Battery.timeText ? Battery.timeText + (Battery.onBattery ? " left" : " to full") : Battery.note
            tint: root.batteryTint
          }

          HudStat {
            visible: Battery.rateW > 0
            label: "Rate"
            value: Battery.rateW.toFixed(1) + " W"
            // the charge's note holds the state when it has no time to show
            note: Battery.timeText ? Battery.note : ""
          }

          HudStat {
            visible: Battery.healthPercent >= 0
            label: "Health"
            value: Battery.healthPercent + "%"
          }
        }

        ToggleState {
          id: fullCharge
          script: "toggle-charge.nu"
          active: panel.visible
        }

        // offered while a charge threshold below full holds the battery, and while a full charge runs; the firmware also
        // waits with no threshold set, where there is nothing to lift
        PanelRow {
          visible: fullCharge.available && (fullCharge.state === "on" || Battery.held)
          width: parent.width
          label: "Full charge once"
          stateMarker: true
          on: fullCharge.state === "on"
          onActivated: Quickshell.execDetached([fullCharge.path, "toggle"])
        }
      }

      Column {
        visible: root.topWanted
        width: parent.width
        spacing: Style.spacing.sm

        PanelSeparator {}

        PanelSectionHeader { text: "Top processes" }

        Row {
          id: procSplit
          width: parent.width
          spacing: Style.spacing.sm

          // fixed columns and row counts: a sample rebinds the rows instead of making them anew
          Repeater {
            model: ["cpu", "mem"]

            Column {
              id: topColumn
              required property string modelData
              readonly property var items: root.stats.top ? root.stats.top[modelData] : root.topPending

              width: (procSplit.width - procSplit.spacing) / 2
              spacing: Style.spacing.hair

              Label {
                text: topColumn.modelData
                color: Colors.menu.text
                caption: true
                font.capitalization: Font.AllUppercase
                font.letterSpacing: Style.labelTracking
              }

              Repeater {
                model: topColumn.items.length

                Row {
                  id: procRow
                  required property int index
                  readonly property var modelData: topColumn.items[index] || { name: "--", pct: null }

                  width: parent ? parent.width : 0
                  spacing: Style.spacing.xs

                  Label {
                    width: parent.width - procPct.width - parent.spacing
                    text: procRow.modelData.name
                    elide: Text.ElideRight
                    dim: procRow.modelData.pct === null
                    caption: true
                  }

                  Label {
                    id: procPct
                    width: Style.space(44)
                    text: procRow.modelData.pct === null ? "--"
                      : (procRow.modelData.pct >= 100 ? Math.round(procRow.modelData.pct) : procRow.modelData.pct.toFixed(1)) + "%"
                    horizontalAlignment: Text.AlignRight
                    dim: true
                    caption: true
                    font.features: { "tnum": 1 }
                  }
                }
              }
            }
          }
        }
      }

      PanelSeparator {}

      PanelSectionHeader { text: "Power mode" }

      ToggleState {
        id: powerMode
        script: "toggle-powermode.nu"
        active: panel.visible
      }

      ButtonGroup {
        width: parent.width
        fill: true
        spacing: Style.spacing.xs
        options: [
          { value: "auto",        label: "Auto" },
          { value: "power-saver", label: "Power saver" },
          { value: "balanced",    label: "Balanced" },
          { value: "performance", label: "Performance" }
        ]
        value: powerMode.state
        onChanged: function(value) { Quickshell.execDetached([powerMode.path, String(value)]) }
      }

      PanelSeparator {}

      PanelRow {
        width: parent.width
        glyph: "\u{f02ca}"
        label: "Disk speed test"
        onActivated: root.summon("panel.speedtest", "{\"mode\":\"disk\"}")
      }
    }
  }

  component Stat: Row {
    id: stat
    property string glyph: ""
    property string value: ""
    property string widest: ""
    property color tint: Colors.bar.text
    property color glyphTint: Colors.textDim

    spacing: Style.spacing.xs

    Label {
      anchors.verticalCenter: parent.verticalCenter
      text: parent.glyph
      color: parent.glyphTint
      icon: true
      font.pixelSize: Style.font.icon
    }

    // digits right-aligned in the slot stay put against the next glyph; a reading past widest widens it
    Label {
      id: slotText
      anchors.verticalCenter: parent.verticalCenter
      width: Math.max(Math.ceil(sizer.implicitWidth), implicitWidth)
      horizontalAlignment: Text.AlignRight
      text: parent.value + Colors.alertMark(parent.tint)
      color: Colors.textFor(parent.tint)
      font.letterSpacing: Style.displayTracking
      font.features: { "tnum": 1 }

      Text {
        id: sizer
        visible: false
        textFormat: Text.PlainText
        text: stat.widest
        font.family: slotText.font.family
        font.pixelSize: slotText.font.pixelSize
        font.letterSpacing: slotText.font.letterSpacing
        font.features: { "tnum": 1 }
      }
    }
  }

  component HardwareLine: Label {
    width: parent.width
    color: Colors.menu.text
    caption: true
    wrapMode: Text.WordWrap
  }

  component HudStat: MetricRow {
    width: parent ? (parent.width - (parent as Grid).spacing) / 2 : 0
    valueSize: Style.font.title
  }

  component Meter: MetricRow {
    valueBeside: true
  }
}
