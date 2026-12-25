pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Effects
import Quickshell.Io
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "weather"
  barPriority: 10
  hoverPanel: true
  hoverFill: true

  property var report: null
  property string failNote: ""
  property real updatedMs: 0
  readonly property var retryDelaysMs: [5, 10, 20, 40, 80, 160, 300].map(function (s) { return s * 1000 })
  readonly property int staleAfterMs: 2 * 60 * 60 * 1000

  readonly property var current: report && report.current ? report.current : null
  readonly property var hourly: report && report.hourly ? report.hourly : []
  readonly property var daily: report && report.daily ? report.daily : []
  readonly property var forecast: daily.length > 1 ? daily.slice(1) : []
  readonly property var hourlyTemps: hourly.map(function (h) { return Number(h.temp) })
  readonly property real hourlyTempMin: hourlyTemps.length > 0 ? Math.min.apply(null, hourlyTemps) : 0
  readonly property real hourlyTempMax: hourlyTemps.length > 0 ? Math.max.apply(null, hourlyTemps) : 0
  readonly property string units: report && report.units ? report.units.temp : "\u00b0C"
  readonly property string windUnits: report && report.units ? report.units.wind : "km/h"
  readonly property string precipUnits: report && report.units && report.units.precip ? report.units.precip : "mm"
  readonly property string pressureUnits: report && report.units && report.units.pressure ? report.units.pressure : "hPa"

  readonly property var wmo: [
    [0, 0, "\u{f0599}", "\u{f0594}", "clear"],
    [1, 1, "\u{f0595}", "\u{f0f31}", "mainly clear"],
    [2, 2, "\u{f0595}", "\u{f0f31}", "partly cloudy"],
    [3, 3, "\u{f0590}", "\u{f0590}", "overcast"],
    [45, 48, "\u{f0591}", "\u{f0591}", "fog"],
    [51, 55, "\u{f0597}", "\u{f0597}", "drizzle"],
    [56, 57, "\u{f067f}", "\u{f067f}", "freezing drizzle"],
    [61, 65, "\u{f0596}", "\u{f0596}", "rain"],
    [66, 67, "\u{f067f}", "\u{f067f}", "freezing rain"],
    [71, 77, "\u{f0598}", "\u{f0598}", "snow"],
    [80, 82, "\u{f0596}", "\u{f0596}", "showers"],
    [85, 86, "\u{f0598}", "\u{f0598}", "snow showers"],
    [95, 95, "\u{f067e}", "\u{f067e}", "thunderstorm"],
    [96, 99, "\u{f0592}", "\u{f0592}", "thunderstorm, hail"]
  ]

  function wmoFor(code) {
    console.assert(typeof code !== "object" || code === null, "wmoFor: takes a weather code, not", code)
    console.assert(wmo.length > 0, "wmoFor: no code has a name", code)
    var c = Number(code)
    for (let i = 0; i < wmo.length; i++) if (c >= wmo[i][0] && c <= wmo[i][1]) return wmo[i]
    return [c, c, "\u{f0590}", "\u{f0590}", "--"]
  }

  function iconFor(code, isDay) {
    const icon = wmoFor(code)[Number(isDay) === 0 ? 3 : 2]
    console.assert(typeof icon === "string", "iconFor: no glyph for", code)
    console.assert(icon !== "", "iconFor: an empty glyph for", code)
    return icon
  }
  function labelFor(code) {
    const label = wmoFor(code)[4]
    console.assert(typeof label === "string", "labelFor: no name for", code)
    console.assert(label !== "", "labelFor: an empty name for", code)
    return label
  }

  function compass(deg) {
    console.assert(typeof deg !== "object" || deg === null, "compass: takes a bearing, not", deg)
    var pts = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
    console.assert(pts.length === 8, "compass: a point per 45 degrees, not", pts.length)
    return pts[Math.round(Number(deg) / 45) % 8]
  }

  // a temperature with its unit; the chart axis and the day tiles, under the hero that names it, keep the bare degree
  function t(v) {
    console.assert(typeof v !== "object" || v === null, "t: takes a temperature, not", v)
    console.assert(typeof root.units === "string", "t: a temperature without its unit", v)
    return Number(v).toFixed(1) + root.units
  }
  function precip(v) {
    console.assert(typeof v !== "object" || v === null, "precip: takes an amount, not", v)
    const scale = root.precipUnits === "inch" ? 100 : 10
    console.assert(Number.isInteger(Math.log10(scale)), "precip: rounds to no decimal place", scale)
    return Math.round(Number(v) * scale) / scale
  }
  function degrees(v) {
    console.assert(typeof v !== "object" || v === null, "degrees: takes a temperature, not", v)
    console.assert(typeof v !== "boolean", "degrees: takes a temperature, not a flag", v)
    return Number(v).toFixed(1) + "\u00b0"
  }
  function n0(v) {
    console.assert(typeof v !== "object" || v === null, "n0: takes a number, not", v)
    console.assert(typeof v !== "boolean", "n0: takes a number, not a flag", v)
    return Math.round(Number(v))
  }

  implicitWidth: trigger.implicitWidth + Style.bar.itemPaddingX * 2

  // weather.nu gives each warning's start and end as unix seconds, so it counts down and drops once it expires
  property var alertsFetched: []
  property real alertsNowMs: 0
  readonly property int alertsTickMs: 60 * 1000
  readonly property var alerts: alertsFetched.filter(a => a.expiresAtMs === null || a.expiresAtMs > alertsNowMs)
  property int countryOthers: 0

  readonly property var topAlert: alerts.length > 0 ? alerts[0] : null
  readonly property bool alertProminent: topAlert !== null && Number(topAlert.level) >= 3

  function alertColor(level) {
    console.assert(typeof level !== "object" || level === null,
      "alertColor: takes a warning's level, not the warning", level)
    const tint = [Colors.warn, Colors.severe, Colors.urgent][Number(level) - 2] || Colors.menu.text
    console.assert(tint !== undefined, "alertColor: no color for", level)
    return tint
  }

  function alertTextColor(level) {
    const c = alertColor(level)
    console.assert(Style.tintFillAlpha < 1, "alertTextColor: the text lies on its own color", level)
    console.assert(c !== undefined, "alertTextColor: no color for", level)
    return Colors.textOnFill(c, Util.alpha(c, Style.tintFillAlpha))
  }

  function alertLabel(level) {
    console.assert(typeof level !== "object" || level === null,
      "alertLabel: takes a warning's level, not the warning", level)
    const label = ["YELLOW", "ORANGE", "RED"][Number(level) - 2] || "MINOR"
    console.assert(label !== "", "alertLabel: no name for", level)
    return label
  }

  property var field: ({})
  readonly property var fieldCells: field.cells || []

  property var radar: ({})
  readonly property var radarFrames: radar.frames || []
  readonly property int radarSpanKm: radar.spanKm || 0

  // weather.nu's topography mask, shown only under frames made at its exact extent, so the two always align
  property var base: ({})
  readonly property bool baseShown: !!base.file && !!radar.extent && base.extent === radar.extent

  readonly property string radarAttribution: {
    var names = [String(radar.attribution || "")].concat(baseShown ? base.attribution || [] : [])
    return names.filter((n, i) => n !== "" && names.indexOf(n) === i).join(", ")
  }

  readonly property real radarReachKm: radarSpanKm > 0 ? radarSpanKm / 2 : 0

  readonly property int radarRingStepKm: {
    if (radarReachKm <= 0) return 0
    const nice = [5, 10, 20, 25, 50, 100, 200, 250, 500, 1000]
    return nice.filter(step => step <= radarReachKm / 3).pop() ?? nice[0]
  }

  readonly property var radarRingsKm: {
    var out = []
    if (radarRingStepKm <= 0) return out
    for (let km = radarRingStepKm; km <= radarReachKm; km += radarRingStepKm)
      out.push(km)
    return out
  }

  // the map is centred on home, so it stays off the stream: hidden while OBS is live or its state unknown
  readonly property bool radarShown: !ObsProcess.live
  property int radarIndex: 0
  onRadarChanged: radarIndex = 0
  property bool radarPlaying: true
  readonly property var radarFrame: radarFrames.length > 0
    ? radarFrames[Math.min(radarIndex, radarFrames.length - 1)] : null

  JsonProcess {
    id: forecastProc
    command: [Paths.barWidget("weather.nu"), "forecast"]
    minAgeMs: 60 * 1000
    intervalMs: panel.visible ? 30 * 60 * 1000 : 60 * 60 * 1000
    retryDelaysMs: root.retryDelaysMs
    onParsed: function (d) {
      if (d.ok) {
        root.report = d
        root.updatedMs = Date.now() - (d.stale ? Number(d.ageMin || 0) * 60000 : 0)
      }
      if (d.ok && !d.stale) {
        root.failNote = ""
        forecastProc.retryStop()
        return
      }
      root.failNote = String(d.error || "no answer")
      forecastProc.retryStart()
    }
    onFailed: root.failNote = "no answer"
  }

  JsonProcess {
    id: alertsProc
    command: [Paths.barWidget("weather.nu"), "alerts"]
    minAgeMs: 60 * 1000
    intervalMs: panel.visible ? 30 * 60 * 1000 : 60 * 60 * 1000
    retryDelaysMs: root.retryDelaysMs
    onParsed: function (d) {
      if (!d.ok) {
        alertsProc.retryStart()
        return
      }
      alertsProc.retryStop()
      const atMs = seconds => seconds === null || seconds === undefined ? null : Number(seconds) * 1000
      root.alertsNowMs = Date.now()
      root.alertsFetched = (d.alerts || []).map(a => Object.assign({}, a, {
        startsAtMs: atMs(a.startsAt), expiresAtMs: atMs(a.endsAt)
      }))
      root.countryOthers = d.countryOthers || 0
    }
  }

  // ticks each minute, and at the next warning's end so it drops on time
  readonly property real alertsNextEndMs: Math.min(...alertsFetched.map(a => a.expiresAtMs)
    .filter(endMs => endMs !== null && endMs > alertsNowMs), Infinity)

  Timer {
    interval: Math.max(1000, Math.min(root.alertsTickMs, root.alertsNextEndMs - root.alertsNowMs))
    running: root.alertsFetched.length > 0
    repeat: true
    onTriggered: root.alertsNowMs = Date.now()
  }

  // the last published frames show at once, after a shell reload too; a fetch takes up to a minute, then replaces them
  component RadarCacheFile: FileView {
    signal published(var reply)
    // absent until the first fetch publishes it
    printErrors: false
    onLoaded: {
      try {
        const d = JSON.parse(text())
        if (d.ok) published(d)
      } catch (e) {
        console.warn("radar cache: " + path + ": " + e)
      }
    }
  }

  RadarCacheFile {
    path: Paths.cache + "/radar/frames.json"
    onPublished: reply => { if (root.radarFrames.length === 0) root.radar = reply }
  }

  RadarCacheFile {
    path: Paths.cache + "/radar/base.json"
    onPublished: reply => { if (!root.base.file) root.base = reply }
  }

  // the radar refreshes while the panel shows, at most every radarRefreshMs, so reopening reuses the last frames
  readonly property int radarRefreshMs: 10 * 60 * 1000

  Timer {
    interval: 60 * 1000
    running: panel.visible
    repeat: true
    triggeredOnStart: true
    onTriggered: radarProc.refresh()
  }

  JsonProcess {
    id: radarProc
    command: [Paths.barWidget("weather.nu"), "radar"]
    minAgeMs: root.radarRefreshMs
    onParsed: function (d) {
      if (d.radar.ok) root.radar = d.radar
      if (d.field.ok) root.field = d.field
      // a failed base is one for a new extent, so the old mask would sit misaligned
      root.base = d.base && d.base.ok ? d.base : ({})
    }
  }

  Row {
    id: trigger
    anchors.centerIn: parent
    spacing: Style.spacing.xs

    Label {
      id: alertGlyph
      anchors.verticalCenter: parent.verticalCenter
      visible: root.alertProminent
      text: "\u{f0026}"
      color: root.topAlert ? root.alertColor(root.topAlert.level) : Colors.urgent
      icon: true
      font.pixelSize: Style.font.icon
      layer.enabled: Style.fx.glow > 0 && root.alertProminent
      layer.effect: Glow { shadowColor: root.topAlert ? root.alertColor(root.topAlert.level) : Colors.urgent }

      readonly property int flashCount: 3

      SequentialAnimation on opacity {
        id: alertFlash
        running: false
        loops: alertGlyph.flashCount
        NumberAnimation { to: Style.emphasis.faint; duration: Style.motion.base; easing.type: Style.motion.ambientEasing }
        NumberAnimation { to: 1.0; duration: Style.motion.base; easing.type: Style.motion.ambientEasing }
      }

      Connections {
        target: root
        function onAlertProminentChanged() {
          console.assert(!root.alertProminent || root.topAlert !== null,
            "onAlertProminentChanged: flashes for no warning")
          console.assert(alertGlyph.flashCount > 0,
            "onAlertProminentChanged: a flash that does not show", alertGlyph.flashCount)
          if (root.alertProminent && Style.motion.enabled) alertFlash.restart()
        }
      }
    }

    Label {
      anchors.verticalCenter: parent.verticalCenter
      text: root.current ? root.iconFor(root.current.code, root.current.isDay) : "\u{f0590}"
      color: Colors.bar.text
      icon: true
      font.pixelSize: Style.font.icon
    }

    Label {
      anchors.verticalCenter: parent.verticalCenter
      visible: root.current !== null
      text: root.current ? root.t(root.current.temp) : ""
      color: Colors.bar.text
    }

    DataState {
      anchors.verticalCenter: parent.verticalCenter
      loading: forecastProc.running
      error: root.failNote
      updatedMs: root.updatedMs
      staleAfterMs: root.staleAfterMs
    }
  }

  Timer {
    interval: 250
    repeat: true
    running: panel.visible && root.radarShown && root.radarPlaying && root.radarFrames.length > 1
    onTriggered: root.radarIndex = (root.radarIndex + 1) % root.radarFrames.length
  }

  HoverPanel {
    id: panel
    anchorWidget: root
    title: "Weather"
    onOpened: { forecastProc.refresh(); alertsProc.refresh() }
    implicitWidth: Style.panelWidth.wide

    component AxisLabel: Label {
      dim: true
      caption: true
    }

    component TileLabel: Label {
      width: parent.width
      horizontalAlignment: Text.AlignHCenter
    }

    Column {
      id: content
      width: parent.width
      spacing: Style.spacing.sm

      Column {
        width: parent.width
        spacing: Style.spacing.xs
        visible: root.alerts.length > 0

        Repeater {
          model: root.alerts
          delegate: Rectangle {
            id: alertItem
            required property var modelData
            readonly property color textColor: root.alertTextColor(modelData.level)
            width: content.width
            height: alertRow.implicitHeight + Style.spacing.xs * 2
            color: Util.alpha(root.alertColor(alertItem.modelData.level), Style.tintFillAlpha)
            Rectangle {
              width: Style.space(3)
              height: parent.height
              color: root.alertColor(alertItem.modelData.level)
            }

            Column {
              id: alertRow
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.leftMargin: Style.spacing.sm
              anchors.rightMargin: Style.spacing.sm
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.spacing.xxs

              Row {
                width: parent.width
                spacing: Style.spacing.xs
                Label {
                  anchors.verticalCenter: parent.verticalCenter
                  text: "\u{f0026}"
                  color: alertItem.textColor
                  icon: true
                  caption: true
                }
                Label {
                  anchors.verticalCenter: parent.verticalCenter
                  text: root.alertLabel(alertItem.modelData.level)
                  color: alertItem.textColor
                  caption: true
                  font.letterSpacing: Style.headerTracking
                  font.bold: true
                }
                Label {
                  anchors.verticalCenter: parent.verticalCenter
                  text: alertItem.modelData.event || alertItem.modelData.kind || "weather warning"
                  color: Colors.menu.text
                  caption: true
                  elide: Text.ElideRight
                  width: Math.max(0, parent.width - x)
                }
              }

              Label {
                width: parent.width
                text: {
                  var bits = []
                  const startsAtMs = alertItem.modelData.startsAtMs
                  const expiresAtMs = alertItem.modelData.expiresAtMs
                  if (startsAtMs !== null && startsAtMs > root.alertsNowMs)
                    bits.push("starts in " + Util.span((startsAtMs - root.alertsNowMs) / 60000))
                  if (expiresAtMs !== null) bits.push("ends in " + Util.span((expiresAtMs - root.alertsNowMs) / 60000))
                  bits.push(alertItem.modelData.scope === "here" ? "your area" : "your region")
                  if (alertItem.modelData.certainty) bits.push(String(alertItem.modelData.certainty).toLowerCase())
                  return bits.join(" :: ")
                }
                caption: true
                elide: Text.ElideRight
              }
            }
          }
        }

        Label {
          width: parent.width
          visible: root.countryOthers > 0
          text: Util.count(root.countryOthers, "more warning") + " elsewhere in your country"
          dim: true
          caption: true
        }
      }

      PanelSeparator { visible: root.alerts.length > 0 }

      Row {
        width: parent.width
        spacing: Style.spacing.sm

        Label {
          anchors.verticalCenter: parent.verticalCenter
          text: root.current ? root.iconFor(root.current.code, root.current.isDay) : "\u{f0590}"
          color: Colors.accentText
          icon: true
          font.pixelSize: Style.font.displayLarge
          layer.enabled: Style.fx.glow > 0
          layer.effect: Glow {}
        }

        Column {
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.spacing.xxs

          Label {
            text: root.current ? root.t(root.current.temp) : "--"
            color: Colors.menu.text
            font.pixelSize: Style.font.display
            font.letterSpacing: Style.displayTracking
            layer.enabled: Style.fx.glow > 0
            layer.effect: Glow {}
          }

          Label {
            text: root.current
              ? root.labelFor(root.current.code) + " :: feels " + root.t(root.current.feelsLike)
              : (root.failNote ? "> NO DATA :: " + root.failNote + ", retrying" : "--")
            dim: true
            caption: true
          }
        }
      }

      Grid {
        id: statGrid
        width: parent.width
        columns: 4
        rowSpacing: Style.spacing.xs
        columnSpacing: Style.spacing.xs
        visible: root.current !== null
        readonly property real cellWidth: (width - columnSpacing * (columns - 1)) / columns

        component StatCell: MetricRow {
          width: statGrid.cellWidth
        }

        StatCell {
          // a zero reading hides: dry, no chance, night-time uv say nothing a cell must show
          visible: root.current !== null && Number(root.current.precip) > 0
          glyph: "\u{f0597}"; label: "Rain now"
          // an inch takes two decimals for what a millimetre shows in one
          value: root.current ? root.precip(root.current.precip) + " " + root.precipUnits : "--"
        }

        StatCell {
          visible: root.hourly.length > 0 && Number(root.hourly[0].pop) > 0
          glyph: "\u{f054a}"; label: "Rain chance"
          value: root.hourly.length > 0 ? root.n0(root.hourly[0].pop) + "%" : "--"
        }

        StatCell { glyph: "\u{f058e}"; label: "Humidity"; value: root.current ? root.n0(root.current.humidity) + "%" : "--" }
        StatCell { glyph: "\u{f0590}"; label: "Cloud"; value: root.current ? root.n0(root.current.cloud) + "%" : "--" }

        StatCell {
          glyph: "\u{f0390}"; glyphRotation: root.current ? Number(root.current.windDir) + 180 : 0
          label: "Wind"
          value: root.current
            ? root.n0(root.current.wind) + " " + root.windUnits + " " + root.compass(root.current.windDir)
            : "--"
        }

        StatCell { glyph: "\u{f059d}"; label: "Gusts"; value: root.current ? root.n0(root.current.gust) + " " + root.windUnits : "--" }

        StatCell {
          glyph: "\u{f029a}"; label: "Pressure"
          value: root.current ? root.n0(root.current.pressure) + " " + root.pressureUnits : "--"
        }

        StatCell {
          visible: root.current !== null && Number(root.current.uv) >= 0.5
          glyph: "\u{f0599}"; label: "UV"
          value: root.current ? (Math.round(Number(root.current.uv) * 10) / 10) : "--"
        }
      }

      PanelSeparator { visible: root.hourly.length > 0 }
      PanelSectionHeader { visible: root.hourly.length > 0; text: "Next 24 hours" }

      // one meteogram: the temperature curve with precip-chance bars behind it, on a shared time axis
      Item {
        id: hourlyChart
        width: parent.width
        height: plot.height + Style.spacing.xs + ticks.height
        visible: root.hourly.length > 0

        readonly property real axisWidth: Math.max(tempMaxLabel.implicitWidth, tempMinLabel.implicitWidth)
        readonly property real rainAxisWidth: Math.max(rainMaxLabel.implicitWidth, rainMinLabel.implicitWidth)
        readonly property real plotX: axisWidth + Style.spacing.xs
        readonly property real plotWidth: width - plotX - rainAxisWidth - Style.spacing.xs
        readonly property int count: Math.max(1, root.hourly.length)
        readonly property real gap: 1
        readonly property real slot: (plotWidth + gap) / count
        readonly property real barWidth: slot - gap
        function slotCenter(i) {
          console.assert(i >= 0, "slotCenter: no hour", i)
          console.assert(hourlyChart.count >= 1, "slotCenter: a chart without a slot", hourlyChart.count)
          return plotX + i * slot + barWidth / 2
        }

        Item {
          id: plot
          width: parent.width
          height: Style.space(64)

          AxisLabel { id: tempMaxLabel; anchors.top: parent.top; x: hourlyChart.axisWidth - implicitWidth; text: root.degrees(root.hourlyTempMax) }
          AxisLabel {
            id: tempMinLabel
            anchors.bottom: parent.bottom
            x: hourlyChart.axisWidth - implicitWidth
            text: root.degrees(root.hourlyTempMin)
          }
          AxisLabel { id: rainMaxLabel; anchors.top: parent.top; anchors.right: parent.right; text: "100%" }
          AxisLabel { id: rainMinLabel; anchors.bottom: parent.bottom; anchors.right: parent.right; text: "0%" }

          // precip-chance bars first so they sit behind the temperature curve
          Repeater {
            model: root.hourly
            delegate: Rectangle {
              id: hourBar
              required property var modelData
              required property int index
              x: hourlyChart.plotX + index * hourlyChart.slot
              width: hourlyChart.barWidth
              height: Math.max(0, plot.height * Math.max(0, Math.min(100, Number(hourBar.modelData.pop) || 0)) / 100)
              anchors.bottom: parent.bottom
              color: Util.alpha(Colors.accent, 0.35)
              antialiasing: false

              Rectangle {
                width: parent.width
                height: Math.min(parent.height, Style.spacing.xxs)
                color: Colors.accent
              }
            }
          }

          Sparkline {
            x: hourlyChart.slotCenter(0)
            width: hourlyChart.slotCenter(hourlyChart.count - 1) - x
            height: parent.height
            color: Colors.menu.text
            glow: true
            minValue: root.hourlyTempMin - 1
            maxValue: root.hourlyTempMax + 1
            values: root.hourlyTemps
          }
        }

        Item {
          id: ticks
          y: plot.height + Style.spacing.xs
          width: parent.width
          height: tickProbe.implicitHeight

          Column {
            id: tickProbe
            visible: false
            Text { text: "0"; font.family: Style.font.iconFamily; font.pixelSize: Style.font.iconSmall }
            Text { text: "0"; font.family: Style.font.family; font.pixelSize: Style.font.caption }
          }

          Repeater {
            model: root.hourly
            delegate: Column {
              id: hourTick
              required property var modelData
              required property int index
              visible: index % 6 === 0
              x: hourlyChart.slotCenter(index) - width / 2
              Label {
                anchors.horizontalCenter: parent.horizontalCenter
                text: root.iconFor(hourTick.modelData.code, hourTick.modelData.isDay)
                color: Colors.accentText
                font.family: Style.font.iconFamily; font.pixelSize: Style.font.iconSmall
              }
              Label {
                anchors.horizontalCenter: parent.horizontalCenter
                text: hourTick.modelData.h
                dim: true
                caption: true
              }
            }
          }
        }
      }

      PanelSeparator { visible: root.forecast.length > 0 }
      PanelSectionHeader { visible: root.forecast.length > 0; text: "3-day forecast" }

      Row {
        width: parent.width
        visible: root.forecast.length > 0
        spacing: Style.spacing.xs

        Repeater {
          model: root.forecast
          delegate: Rectangle {
            id: dayTile
            required property var modelData
            width: (content.width - Style.spacing.xs * (root.forecast.length - 1)) / Math.max(1, root.forecast.length)
            implicitHeight: tile.implicitHeight + Style.spacing.sm * 2
            color: Style.normalFill

            Column {
              id: tile
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.top: parent.top
              anchors.leftMargin: Style.spacing.xs
              anchors.rightMargin: Style.spacing.xs
              anchors.topMargin: Style.spacing.sm
              spacing: Style.spacing.xs

              TileLabel {
                text: dayTile.modelData.label
                color: Colors.accentText
                caption: true
                font.bold: true
                font.capitalization: Font.AllUppercase
                font.letterSpacing: Style.headerTracking
              }
              TileLabel {
                text: dayTile.modelData.windy ? "\u{f059d}" : root.iconFor(dayTile.modelData.code, 1)
                color: Colors.menu.text
                font.family: Style.font.iconFamily; font.pixelSize: Style.font.heading
              }
              TileLabel {
                text: dayTile.modelData.windy ? "windy" : root.labelFor(dayTile.modelData.code)
                dim: true
                caption: true
                elide: Text.ElideRight
              }
              TileLabel {
                text: root.degrees(dayTile.modelData.hi) + " " + root.degrees(dayTile.modelData.lo)
                color: Colors.menu.text
                caption: true
              }
              TileLabel {
                text: "\u{f0597} " + root.n0(dayTile.modelData.pop) + "%"
                dim: true
                font.family: Style.font.iconFamily; font.pixelSize: Style.font.caption
              }
            }
          }
        }
      }

      PanelSeparator { visible: root.radarShown }
      PanelSectionHeader { visible: root.radarShown; text: "Radar"; suffix: root.radarSpanKm > 0 ? ":: " + root.radarSpanKm + " km across" : "" }

      Item {
        id: radarBox
        width: parent.width
        height: Math.round(width * 0.5)
        visible: root.radarShown && root.radarFrames.length > 0
        clip: true

        readonly property real imgSize: width
        readonly property real yOffset: (height - imgSize) / 2

        // one square layer centred in the box, its white mask tinted by the theme
        component RadarLayer: Image {
          id: radarLayer
          property color tint
          y: radarBox.yOffset
          width: radarBox.imgSize
          height: radarBox.imgSize
          sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
          sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
          fillMode: Image.PreserveAspectFit
          asynchronous: true
          smooth: true
          layer.enabled: true
          layer.effect: MultiEffect {
            colorization: 1
            colorizationColor: radarLayer.tint
          }
        }

        // the topography: relief, water and borders as one ink mask, tinted to a quiet backdrop under the rain
        RadarLayer {
          visible: root.baseShown
          source: root.baseShown ? Util.fileUrl(root.base.file) : ""
          tint: Colors.textDim
        }

        // weather.nu folds the provider's scale into a white mask stepped by rate, so rain takes the accent
        RadarLayer {
          source: root.radarFrame ? Util.fileUrl(root.radarFrame.file) : ""
          // the loop swaps source every frame; without this the box is empty until the next frame decodes
          retainWhileLoading: true
          cache: true
          tint: Colors.accentText
        }

        Rectangle {
          anchors.fill: parent
          color: "transparent"
          border.width: Style.normalBorderWidth
          border.color: Util.alpha(Colors.accent, Style.hoverBorderAlpha)
        }

        Canvas {
          id: fieldCanvas
          anchors.fill: parent
          antialiasing: true
          renderStrategy: Canvas.Threaded
          renderTarget: Canvas.FramebufferObject

          readonly property var cells: root.fieldCells
          readonly property var rings: root.radarRingsKm
          readonly property string labelFont: Style.font.caption + 'px "' + Style.font.family + '"'
          onCellsChanged: requestPaint()
          onRingsChanged: requestPaint()
          onLabelFontChanged: requestPaint()
          onWidthChanged: requestPaint()
          onHeightChanged: requestPaint()
          Component.onCompleted: requestPaint()

          Connections {
            target: Colors
            function onForegroundChanged() {
              console.assert(Colors.foreground.a > 0,
                "onForegroundChanged: the field turns invisible", Colors.foreground)
              console.assert(fieldCanvas.labelFont.includes("px"),
                "onForegroundChanged: a font without its size", fieldCanvas.labelFont)
              fieldCanvas.requestPaint()
            }
            function onAccentChanged() {
              console.assert(Colors.accent.a > 0, "onAccentChanged: the marker turns invisible", Colors.accent)
              console.assert(fieldCanvas.cells !== undefined, "onAccentChanged: no field to paint")
              fieldCanvas.requestPaint()
            }
          }

          function bilinear(field, n, gx, gy) {
            console.assert(n > 1, "bilinear: nothing to read between", n)
            console.assert(field.length >= n * n, "bilinear: a field with a gap", n, field.length)
            var x = Math.max(0, Math.min(n - 1.0001, gx))
            var y = Math.max(0, Math.min(n - 1.0001, gy))
            var x0 = Math.floor(x), y0 = Math.floor(y)
            var fx = x - x0, fy = y - y0
            return field[y0 * n + x0] * (1 - fx) * (1 - fy)
                 + field[y0 * n + x0 + 1] * fx * (1 - fy)
                 + field[(y0 + 1) * n + x0] * (1 - fx) * fy
                 + field[(y0 + 1) * n + x0 + 1] * fx * fy
          }

          onPaint: {
            var ctx = getContext("2d")
            ctx.reset()
            const cells = root.fieldCells
            if (cells.length === 0) return

            var n = Math.round(Math.sqrt(cells.length))
            if (n < 2 || n * n !== cells.length) return

            var S = radarBox.imgSize
            var oy = radarBox.yOffset
            function px(u) {
              console.assert(u >= 0, "px: left of the radar", u)
              console.assert(u <= 1, "px: right of the radar", u)
              return u * S
            }
            function py(v) {
              console.assert(v >= 0, "py: above the radar", v)
              console.assert(v <= 1, "py: below the radar", v)
              return oy + v * S
            }
            var level
            function lerp(p, q, vp, vq) {
              console.assert(q >= p, "lerp: the edge runs backwards", p, q)
              console.assert(level !== undefined, "lerp: no isobar to cross it")
              return p + (q - p) * ((level - vp) / (vq - vp))
            }
            function seg(p, q) {
              console.assert(p !== q, "seg: a line to where it starts")
              console.assert(p.x !== undefined, "seg: takes a point, not", p)
              ctx.moveTo(p.x, p.y)
              ctx.lineTo(q.x, q.y)
            }

            function circle(x, y, radius) {
              console.assert(radius >= 0, "circle: a circle of less than nothing", radius)
              console.assert(!isNaN(x), "circle: no centre", x)
              ctx.beginPath()
              ctx.arc(x, y, radius, 0, Math.PI * 2)
            }

            function fillPolygon(points) {
              console.assert(points.length >= 3, "fillPolygon: no area", points)
              console.assert(points.every(point => point.length === 2), "fillPolygon: a point without a place", points)
              ctx.beginPath()
              ctx.moveTo(points[0][0], points[0][1])
              for (const point of points.slice(1)) ctx.lineTo(point[0], point[1])
              ctx.closePath()
              ctx.fill()
            }

            if (cells.every(cell => cell.hpa !== undefined) && root.field.pressureMax - root.field.pressureMin >= 0.8) {
              let isobarStep = 1.0
              let firstIsobar = Math.ceil(root.field.pressureMin / isobarStep) * isobarStep
              ctx.lineWidth = 1
              ctx.strokeStyle = Colors.menu.text
              ctx.globalAlpha = 0.28
              const sub = 6
              const cellsAcross = (n - 1) * sub
              const pressures = cells.map(cell => Number(cell.hpa))
              const samplesAcross = cellsAcross + 1
              const samples = []

              // the finer grid's corners, read by every isobar
              for (let row = 0; row < samplesAcross; row++)
                for (let column = 0; column < samplesAcross; column++)
                  samples.push(bilinear(pressures, n, column / sub, row / sub))

              for (level = firstIsobar; level <= root.field.pressureMax; level += isobarStep) {
                ctx.beginPath()
                for (let msRow = 0; msRow < cellsAcross; msRow++) {
                  for (let msCol = 0; msCol < cellsAcross; msCol++) {
                    let corner = msRow * samplesAcross + msCol
                    let a = samples[corner]
                    let b = samples[corner + 1]
                    let c = samples[corner + samplesAcross + 1]
                    let d = samples[corner + samplesAcross]
                    let idx = (a > level ? 8 : 0) | (b > level ? 4 : 0)
                            | (c > level ? 2 : 0) | (d > level ? 1 : 0)
                    if (idx === 0 || idx === 15) continue

                    let px0 = px(msCol / cellsAcross), px1 = px((msCol + 1) / cellsAcross)
                    let py0 = py(msRow / cellsAcross), py1 = py((msRow + 1) / cellsAcross)
                    let top = { x: lerp(px0, px1, a, b), y: py0 }
                    let right = { x: px1, y: lerp(py0, py1, b, c) }
                    let bottom = { x: lerp(px0, px1, d, c), y: py1 }
                    let left = { x: px0, y: lerp(py0, py1, a, d) }

                    switch (idx) {
                    case 1: case 14: seg(left, bottom); break
                    case 2: case 13: seg(bottom, right); break
                    case 3: case 12: seg(left, right); break
                    case 4: case 11: seg(top, right); break
                    case 6: case 9:  seg(top, bottom); break
                    case 7: case 8:  seg(left, top); break
                    case 5:  seg(left, top); seg(bottom, right); break
                    case 10: seg(left, bottom); seg(top, right); break
                    }
                  }
                }
                ctx.stroke()
              }
              ctx.globalAlpha = 1
            }

            var ux = [], vy = [], maxWind = 1

            for (const cell of cells) {
              let wind = Number(cell.wind) || 0
              let bearing = (Number(cell.dir) + 180) * Math.PI / 180
              ux.push(Math.sin(bearing) * wind)
              vy.push(-Math.cos(bearing) * wind)
              maxWind = Math.max(maxWind, wind)
            }

            var density = 17
            var latticeStep = S / density
            var arrowReach = latticeStep * 0.28

            ctx.strokeStyle = Colors.textDim
            ctx.fillStyle = Colors.textDim
            ctx.lineWidth = 1

            for (let gy = 0; gy < density; gy++) {
              for (let gx = 0; gx < density; gx++) {
                let fu = (gx + 0.5) / density
                let fv = (gy + 0.5) / density
                let x = px(fu), y = py(fv)
                if (y < -arrowReach || y > height + arrowReach) continue

                let sx = bilinear(ux, n, fu * (n - 1), fv * (n - 1))
                let sy = bilinear(vy, n, fu * (n - 1), fv * (n - 1))
                let speed = Math.sqrt(sx * sx + sy * sy)
                if (speed < 0.01) continue
                let dx = sx / speed, dy = sy / speed

                let strength = Math.min(1, speed / maxWind)
                let shaped = Math.sqrt(strength)
                let len = arrowReach * (0.55 + 0.45 * shaped)
                ctx.globalAlpha = 0.13 + 0.29 * shaped

                let tipX = x + dx * len, tipY = y + dy * len
                ctx.beginPath()
                ctx.moveTo(x - dx * len, y - dy * len)
                ctx.lineTo(tipX, tipY)
                ctx.stroke()

                let head = Math.max(1.5, arrowReach * 0.46)
                let ang = Math.atan2(dx, -dy)
                let la = ang + Math.PI * 0.82, ra = ang - Math.PI * 0.82
                fillPolygon([[tipX, tipY], [tipX + Math.sin(la) * head, tipY - Math.cos(la) * head],
                  [tipX + Math.sin(ra) * head, tipY - Math.cos(ra) * head]])
              }
            }

            ctx.globalAlpha = 1

            var centreX = px(0.5), centreY = py(0.5)
            ctx.textAlign = "center"
            ctx.font = fieldCanvas.labelFont

            for (const km of root.radarRingsKm) {
              let rad = S / 2 * (km / root.radarReachKm)
              ctx.strokeStyle = Colors.menu.text
              ctx.globalAlpha = km === root.radarRingStepKm ? 0.26 : 0.15
              ctx.lineWidth = 1
              circle(centreX, centreY, rad)
              ctx.stroke()

              let label = km + " km"
              let lw = ctx.measureText(label).width
              ctx.globalAlpha = 1
              ctx.fillStyle = Colors.surface
              ctx.fillRect(centreX - lw / 2 - 4, centreY - rad - Style.font.caption * 0.80,
                           lw + 8, Style.font.caption * 1.30)
              ctx.fillStyle = Colors.textDim
              ctx.fillText(label, centreX, centreY - rad + Style.font.caption * 0.28)
            }

            ctx.globalAlpha = 1

            var markerR = Math.max(2, S * 0.006)
            circle(centreX, centreY, markerR + 1.8)
            ctx.fillStyle = Colors.surface
            ctx.globalAlpha = 0.9
            ctx.fill()
            ctx.globalAlpha = 1
            circle(centreX, centreY, markerR)
            ctx.fillStyle = Colors.accent
            ctx.fill()

            var cxc = Math.round(width * 0.115)
            var cyc = Math.round(height * 0.78)
            var rr = Math.max(4, Math.min(width, height) * 0.075)

            circle(cxc, cyc, rr + Style.space(3))
            ctx.fillStyle = Colors.surface
            ctx.globalAlpha = 0.85
            ctx.fill()

            ctx.strokeStyle = Colors.menu.text
            ctx.lineWidth = 1
            ctx.globalAlpha = 0.28
            circle(cxc, cyc, rr)
            ctx.stroke()

            ctx.globalAlpha = 0.4

            for (let q = 0; q < 4; q++) {
              let qa = q * Math.PI / 2
              let inner = rr - (q === 0 ? rr * 0.45 : rr * 0.2)
              ctx.beginPath()
              ctx.moveTo(cxc + Math.sin(qa) * inner, cyc - Math.cos(qa) * inner)
              ctx.lineTo(cxc + Math.sin(qa) * rr, cyc - Math.cos(qa) * rr)
              ctx.stroke()
            }

            ctx.globalAlpha = 0.9
            ctx.fillStyle = Colors.accent
            fillPolygon([[cxc, cyc - rr * 0.6], [cxc - rr * 0.19, cyc + rr * 0.15], [cxc + rr * 0.19, cyc + rr * 0.15]])

            ctx.font = fieldCanvas.labelFont
            ctx.textAlign = "center"
            ctx.fillStyle = Colors.textDim
            ctx.globalAlpha = 1
            ctx.fillText("N", cxc, cyc - rr - Style.space(4))
          }
        }

        Scanlines {}
      }

      Row {
        width: parent.width
        visible: root.radarShown && root.radarFrames.length > 0
        spacing: Style.spacing.xs

        Button {
          id: radarPlay
          focusable: true
          variant: "icon"
          iconText: root.radarPlaying ? "\u{f04c}" : "\u{f04b}"
          tooltipText: root.radarPlaying ? "pause radar" : "play radar"
          size: Style.space(22)
          fontSize: Style.font.caption
          onClicked: root.radarPlaying = !root.radarPlaying
        }

        Slider {
          anchors.verticalCenter: parent.verticalCenter
          width: parent.width - radarPlay.width - radarWhen.width - parent.spacing * 2
          minimum: 0
          maximum: Math.max(0, root.radarFrames.length - 1)
          step: 1
          value: root.radarIndex
          onMoved: function (v) {
            root.radarPlaying = false
            root.radarIndex = Math.round(v)
          }
        }

        Label {
          id: radarWhen
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(92)
          horizontalAlignment: Text.AlignRight
          text: {
            if (!root.radarFrame) return ""
            var m = Number(root.radarFrame.minutes)
            if (root.radarFrame.forecast) return "+" + Math.abs(m) + "m forecast"
            return m === 0 ? "now" : Util.ago(-m)
          }
          color: root.radarFrame && root.radarFrame.forecast ? Colors.menu.text : Colors.textDim
          caption: true
        }
      }

      Label {
        width: parent.width
        visible: root.radarShown && root.radarFrames.length === 0
        text: radarProc.running ? "> LOADING RADAR" : "> RADAR UNAVAILABLE"
        dim: true
        caption: true
      }

      Item {
        width: parent.width
        readonly property bool sourceShown: root.radarFrames.length > 0 && root.radarAttribution !== ""
        visible: root.radarShown && (sourceShown || radarPressure.text !== "")
        implicitHeight: radarSource.implicitHeight

        // the radar and topography sources' licences require their attribution next to the image
        Label {
          id: radarSource
          width: parent.width - radarPressure.implicitWidth - Style.spacing.sm
          visible: parent.sourceShown
          text: "SOURCE :: " + root.radarAttribution
          elide: Text.ElideRight
          dim: true
          caption: true
        }

        Label {
          id: radarPressure
          anchors.right: parent.right
          text: root.field.pressureMax > 0
            ? Number(root.field.pressureMin).toFixed(0) + " .. " + Number(root.field.pressureMax).toFixed(0) + " " + root.field.pressureUnits
            : ""
          dim: true
          caption: true
        }
      }
    }
  }
}
