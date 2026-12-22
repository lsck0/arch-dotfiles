pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "display"
  barPriority: 50
  hoverPanel: true
  hoverFill: true

  property real brightnessPct: 50
  property bool brightnessKnown: false
  property bool brightnessDragging: false
  property var monitors: []
  readonly property var activeMonitors: monitors.filter(function (m) { return !m.disabled })

  implicitWidth: button.implicitWidth

  function refreshAllBrightness() {
    for (const monitor of root.activeMonitors) {
      const proc = brightnessGetComponent.createObject(root, { monitorName: monitor.name }) as Process
      proc.running = true
    }
  }

  // one process at a time sets every monitor, the newest asked level next: detached sets per notch land out of order
  property int brightnessPending: -1
  readonly property int brightnessStepPct: 5
  property int brightnessApplying: -1

  function applyBrightnessAll(pct) {
    pct = Math.max(1, Math.min(100, Math.round(pct)))
    root.brightnessPct = pct
    root.brightnessKnown = true
    root.brightnessPending = brightnessSet.running && pct === root.brightnessApplying ? -1 : pct
    root.brightnessFlush()
  }

  function brightnessFlush() {
    if (brightnessSet.running || root.brightnessPending < 0)
      return
    root.brightnessApplying = root.brightnessPending
    root.brightnessPending = -1
    const names = root.activeMonitors.map(function (m) { return m.name })
    brightnessSet.command = ["sh", "-c", 'pct="$1"; script="$2"; shift 2; rc=0; for m; do "$script" set "$m" "$pct" || rc=1; done; exit $rc',
      "sh", String(root.brightnessApplying), Paths.script("monitor-brightness.nu")].concat(names)
    brightnessSet.running = true
  }

  Process {
    id: brightnessSet
    onExited: function (exitCode) {
      const failed = root.brightnessApplying
      root.brightnessApplying = -1
      // a refused level would else stay on the slider; a queued newer set goes first instead of a re-read
      if (exitCode !== 0) {
        console.warn("display: brightness set to " + failed + "% failed, exit " + exitCode)
        if (root.brightnessPending < 0) root.refreshAllBrightness()
      }
      root.brightnessFlush()
    }
  }

  readonly property string gradingCli: Paths.dotfiles + "/configs/desktop/color-grading/scripts/color-grading.py"
  readonly property string shaderScript: Paths.toggle("toggle-shader.nu")
  readonly property string glassScript: Paths.toggle("toggle-glass.nu")
  property var grading: ({ preset: "", default: "", nightlight: false, kelvin: 0, kelvinMin: 0, kelvinMax: 0, schedule: "off", presets: [] })
  property var shaders: ({ current: "off", shaders: [] })
  readonly property int kelvinStep: 100
  // the warmth a drag shows before its release sets it, -1 between drags
  property int kelvinDragged: -1
  property bool toolsExpanded: false

  readonly property var shaderActive: (root.shaders.shaders || []).find(s => s.name === root.shaderName(root.shaders.current)) || null
  readonly property var shadersEveryday: (root.shaders.shaders || []).filter(s => !s.tool)
  readonly property var shadersTools: (root.shaders.shaders || []).filter(s => s.tool)
  // a running tool stays in sight with its row
  readonly property bool toolsShown: root.toolsExpanded || (root.shaderActive !== null && root.shaderActive.tool)

  function presetLabel(name) { const p = (root.grading.presets || []).find(p => p.name === name); return p ? String(p.label) : name }

  // what the bar's glyph marks: night light, a preset other than off and the default, a shader
  readonly property var lookEffects: {
    const on = []
    if (root.grading.nightlight === true) on.push("night light")
    if (root.grading.preset && root.grading.preset !== "off" && root.grading.preset !== root.grading.default)
      on.push(root.presetLabel(root.grading.preset).toLowerCase())
    if (root.shaderActive !== null) {
      const variant = root.shaderVariant(root.shaders.current)
      on.push((root.shaderActive.label + (variant ? " " + variant : "")).toLowerCase())
    }
    return on
  }

  function refreshColor() {
    gradingProc.run()
    shaderProc.run()
  }

  // a press while one runs waits its turn rather than being dropped
  CommandQueue {
    id: colorQueue
    onIdle: root.refreshColor()
  }

  function shaderName(entry) { return String(entry).split(":")[0] }
  function shaderVariant(entry) { var i = String(entry).indexOf(":"); return i < 0 ? "" : String(entry).substring(i + 1) }

  JsonProcess {
    id: gradingProc
    command: [root.gradingCli, "status"]
    onParsed: function(data) { root.grading = data }
  }

  JsonProcess {
    id: shaderProc
    command: [root.shaderScript, "status"]
    onParsed: function(data) { root.shaders = data }
  }

  // focus mode, the schedule, settings and the menu change them too; the bar's glyph shows them, so every change reads
  Connections {
    target: ToggleEvents

    function onChanged(script) {
      if (["toggle-nightlight.nu", "toggle-color-grading.nu", "toggle-shader.nu"].indexOf(script) >= 0) root.refreshColor()
    }
  }

  // layout changes run through toggle-monitor-scale.nu one at a time, each reading the layout the last one left
  readonly property string monitorScript: Paths.toggle("toggle-monitor-scale.nu")

  CommandQueue {
    id: monitorQueue
    onIdle: monitorsProc.run()
  }

  function monitorRun(args) { monitorQueue.enqueue([root.monitorScript].concat(args)) }

  function setMonitorLayout(name, action) {
    if (action.indexOf("mirror:") === 0) root.monitorRun(["layout", name, "mirror", action.substring(7)])
    else root.monitorRun(["layout", name, action])
  }

  readonly property var monitorScales: [1, 1.25, 1.5, 1.666667, 2]

  // saved like mode and position: set persists the scale hyprland settled on
  function setMonitorScale(name, scale) { root.monitorRun(["set", String(scale), name]) }
  function setMonitorMode(name, mode) { root.monitorRun(["mode", name, mode]) }

  function setMonitorPosition(name, placement) {
    const parts = placement.split(":")
    root.monitorRun(["position", name, parts[0], parts[1]])
  }

  readonly property var monitorRelations: [
    { value: "left-of", label: "Left" }, { value: "right-of", label: "Right" },
    { value: "above", label: "Above" }, { value: "below", label: "Below" }
  ]

  // an availableModes entry ("3840x2160@144.00Hz") in the form toggle-monitor-scale.nu mode takes, rate zeros dropped
  function modeParse(entry) {
    const match = /^(\d+)x(\d+)@([\d.]+)Hz$/.exec(String(entry))
    if (!match) return null
    return { resolution: match[1] + "x" + match[2], area: Number(match[1]) * Number(match[2]), rate: String(Number(match[3])) }
  }

  function monitorModes(monitor) {
    return (monitor.availableModes || []).map(root.modeParse).filter(function (m) { return m !== null })
  }

  function monitorResolutions(monitor) {
    const seen = {}
    return root.monitorModes(monitor).filter(function (m) {
      if (seen[m.resolution]) return false
      seen[m.resolution] = true
      return true
    }).sort(function (a, b) { return b.area - a.area }).map(function (m) { return m.resolution })
  }

  function monitorRates(monitor, resolution) {
    const rates = []
    for (const m of root.monitorModes(monitor))
      if (m.resolution === resolution && rates.indexOf(m.rate) < 0) rates.push(m.rate)
    return rates.sort(function (a, b) { return Number(b) - Number(a) })
  }

  function monitorActive(monitor) { return !monitor.disabled && (!monitor.mirrorOf || monitor.mirrorOf === "none") }

  // the layout's logical size, as toggle-monitor-scale.nu places it: mode over scale, axes swapped when turned
  function monitorLogicalSize(monitor) {
    const w = Math.round(monitor.width / monitor.scale)
    const h = Math.round(monitor.height / monitor.scale)
    return monitor.transform % 2 === 1 ? { w: h, h: w } : { w: w, h: h }
  }

  // "<relation>:<other>" when the monitor sits exactly where position <relation> <other> would put it
  function monitorPlacement(monitor) {
    const size = root.monitorLogicalSize(monitor)

    for (const other of root.activeMonitors) {
      if (other.name === monitor.name || !root.monitorActive(other)) continue
      const beside = root.monitorLogicalSize(other)
      if (monitor.y === other.y && monitor.x + size.w === other.x) return "left-of:" + other.name
      if (monitor.y === other.y && monitor.x === other.x + beside.w) return "right-of:" + other.name
      if (monitor.x === other.x && monitor.y + size.h === other.y) return "above:" + other.name
      if (monitor.x === other.x && monitor.y === other.y + beside.h) return "below:" + other.name
    }

    return ""
  }

  function monitorPlacementOptions(monitor) {
    const others = root.activeMonitors.filter(function (m) { return m.name !== monitor.name && root.monitorActive(m) })
    const opts = []
    for (const other of others)
      for (const relation of root.monitorRelations)
        opts.push({ value: relation.value + ":" + other.name, label: relation.label, suffix: others.length > 1 ? other.name : "" })

    return opts
  }

  property string expandedMonitor: ""

  Component {
    id: brightnessGetComponent

    Process {
      id: proc
      property string monitorName: ""
      command: [Paths.script("monitor-brightness.nu"), "get", monitorName]
      stdout: StdioCollector {
        waitForEnd: true
        onStreamFinished: {
          var pct = parseInt(String(text || "").trim(), 10)
          if (!isNaN(pct) && !root.brightnessDragging) {
            root.brightnessPct = pct
            root.brightnessKnown = true
          }
          proc.destroy()
        }
      }
    }
  }

  JsonProcess {
    id: monitorsProc
    command: ["hyprctl", "monitors", "all", "-j"]
    onParsed: function(data) {
      root.monitors = Util.isList(data) ? data : []
      if (!root.brightnessKnown) root.refreshAllBrightness()
    }
  }

  Connections {
    target: Hyprland

    function onRawEvent(event) {
      if (event.name === "monitoradded" || event.name === "monitorremoved") monitorsProc.run()
    }
  }

  Component.onCompleted: {
    monitorsProc.run()
    root.refreshColor()
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\u{f0379}"
    active: root.lookEffects.length > 0
    tooltipText: "Brightness " + (root.brightnessKnown ? Math.round(root.brightnessPct) + "%" : "--")
      + (root.lookEffects.length > 0 ? " :: " + root.lookEffects.join(", ") : "") + " :: scroll +-" + root.brightnessStepPct
    onWheelMoved: function(delta) {
      if (root.brightnessKnown && delta !== 0) root.applyBrightnessAll(root.brightnessPct + (delta > 0 ? 1 : -1) * root.brightnessStepPct)
    }
  }

  HoverPanel {
    id: panel
    anchorWidget: root
    implicitWidth: Style.panelWidth.normal

    onOpened: {
      monitorsProc.run()
      root.refreshAllBrightness()
    }

    title: "Display"

    Column {
      id: content
      width: parent.width
      spacing: Style.spacing.sm

      PanelSectionHeader { text: "Brightness" }

      // the slider is the gauge; the monitor list below counts the monitors
      Fader {
        width: parent.width
        enabled: root.brightnessKnown
        muteable: false
        glyph: "\u{f0379}"
        minimum: 1
        maximum: 100
        integer: true
        step: root.brightnessStepPct
        value: root.brightnessPct
        readoutText: root.brightnessKnown ? Math.round(root.brightnessPct) + "%" : "--"
        onMoved: function(v) { root.brightnessDragging = true; root.brightnessPct = v }
        onReleased: function(v) { root.brightnessDragging = false; root.applyBrightnessAll(v) }
      }

      PanelSeparator {}
      PanelSectionHeader { text: "Monitors" }

      // one row per monitor; its settings open under it, one monitor at a time, a lone monitor always
      Repeater {
        model: root.monitors

        Column {
          id: monitorRow
          required property var modelData
          width: content.width
          spacing: Style.spacing.xs

          readonly property string name: modelData.name
          readonly property bool disabled: !!modelData.disabled
          readonly property string mirrorOf: modelData.mirrorOf && modelData.mirrorOf !== "none" ? modelData.mirrorOf : ""
          readonly property bool active: !disabled && !mirrorOf
          readonly property string layoutValue: disabled ? "off" : (mirrorOf ? "mirror:" + mirrorOf : "extend")
          readonly property bool expanded: root.monitors.length === 1 || root.expandedMonitor === name
          readonly property string resolution: modelData.width + "x" + modelData.height
          readonly property var rates: root.monitorRates(modelData, resolution)

          PanelRow {
            width: parent.width
            upper: false
            label: monitorRow.name
            trailing: (monitorRow.disabled ? "off"
              : monitorRow.resolution + " :: " + Math.round(monitorRow.modelData.refreshRate) + " Hz"
                + (monitorRow.mirrorOf ? " :: mirroring " + monitorRow.mirrorOf
                  : " :: " + (Math.round(monitorRow.modelData.scale * 100) / 100) + "x"))
              + (root.monitors.length > 1 ? (monitorRow.expanded ? "  ^" : "  v") : "")
            onActivated: if (root.monitors.length > 1) root.expandedMonitor = monitorRow.expanded ? "" : monitorRow.name
          }

          Column {
            visible: monitorRow.expanded
            width: parent.width
            spacing: Style.spacing.xs

            ChoiceRow {
              visible: root.monitors.length > 1
              caption: "Layout"
              options: {
                const mirrors = root.monitors.filter(m => m.name !== monitorRow.name && root.monitorActive(m))
                  .map(m => ({ value: "mirror:" + m.name, label: "Mirror", suffix: m.name }))
                const off = mirrors.length > 0 || monitorRow.disabled ? [{ value: "off", label: "Off" }] : []
                return [{ value: "extend", label: "Extend" }].concat(mirrors, off)
              }
              value: monitorRow.layoutValue
              onChanged: function(v) { if (v !== monitorRow.layoutValue) root.setMonitorLayout(monitorRow.name, v) }
            }

            ChoiceRow {
              id: positionChoice
              visible: monitorRow.active && options.length > 1
              caption: "Position"
              options: root.monitorPlacementOptions(monitorRow.modelData)
              value: root.monitorPlacement(monitorRow.modelData)
              onChanged: function(v) { if (v !== positionChoice.value) root.setMonitorPosition(monitorRow.name, v) }
            }

            // a resolution takes its highest rate
            ChoiceRow {
              visible: monitorRow.active && options.length > 1
              caption: "Mode"
              upper: false
              options: root.monitorResolutions(monitorRow.modelData).map(function(r) { return { value: r, label: r } })
              value: monitorRow.resolution
              onChanged: function(v) {
                const rates = root.monitorRates(monitorRow.modelData, v)
                if (v !== monitorRow.resolution && rates.length > 0) root.setMonitorMode(monitorRow.name, v + "@" + rates[0])
              }
            }

            ChoiceRow {
              id: rateChoice
              visible: monitorRow.active && options.length > 1
              caption: "Rate"
              upper: false
              options: monitorRow.rates.map(function(r) { return { value: r, label: r + " Hz" } })
              value: {
                const current = monitorRow.rates.find(r => Math.abs(Number(r) - Number(monitorRow.modelData.refreshRate)) < 0.01)
                return current === undefined ? "" : current
              }
              onChanged: function(v) { if (v !== rateChoice.value) root.setMonitorMode(monitorRow.name, monitorRow.resolution + "@" + v) }
            }

            ChoiceRow {
              visible: !monitorRow.disabled
              caption: "Scale"
              upper: false
              options: root.monitorScales.map(function(s) { return { value: String(s), label: (Math.round(s * 100) / 100) + "x" } })
              value: {
                const current = root.monitorScales.find(s => Math.abs(Number(monitorRow.modelData.scale) - s) < 0.01)
                return current === undefined ? "" : String(current)
              }
              onChanged: function(v) { root.setMonitorScale(monitorRow.name, Number(v)) }
            }
          }
        }
      }

      // a pause first: the click's own pointer motion would wake them (misc:mouse_move_enables_dpms)
      PanelRow {
        width: parent.width
        label: "Screens off"
        trailing: "until input"

        onActivated: {
          root.closePanel()
          Quickshell.execDetached(["sh", "-c", "sleep 1.5; exec \"$0\" off", Paths.config + "/hypr/dpms.nu"])
        }
      }

      PanelSeparator {}
      PanelSectionHeader { text: "Look" }

      // the everyday choices first: one preset at a time as a segmented row, night light, glass, the everyday shaders
      ButtonGroup {
        visible: options.length > 0
        width: parent.width
        fill: true
        spacing: Style.spacing.xs
        options: (root.grading.presets || []).map(function(p) { return { value: p.name, label: String(p.label) } })
        value: root.grading.preset
        onChanged: function(v) { if (v !== root.grading.preset) colorQueue.enqueue([Paths.toggle("toggle-color-grading.nu"), "set", v]) }
      }

      PanelRow {
        width: parent.width
        stateMarker: true
        on: root.grading.nightlight === true
        label: "Night light"
        trailing: root.grading.schedule && root.grading.schedule !== "off" ? root.grading.schedule : ""
        onActivated: colorQueue.enqueue([Paths.toggle("toggle-nightlight.nu"), "toggle"])
      }

      // lower is warmer; set on release, the whitepoint is the warmer of this and the preset's
      Fader {
        visible: root.grading.nightlight === true && root.grading.kelvinMax > root.grading.kelvinMin
        width: parent.width
        muteable: false
        glyph: "\u{f050f}"
        minimum: root.grading.kelvinMin
        maximum: root.grading.kelvinMax
        integer: true
        step: root.kelvinStep
        value: root.kelvinDragged >= 0 ? root.kelvinDragged : root.grading.kelvin
        readoutText: value + " K"
        readoutWidest: root.grading.kelvinMax + " K"
        onMoved: function(v) { root.kelvinDragged = Math.round(v / root.kelvinStep) * root.kelvinStep }
        // the set value shows at once, the queue's re-read confirms it
        onReleased: function(v) {
          const kelvin = Math.round(v / root.kelvinStep) * root.kelvinStep
          root.kelvinDragged = -1
          root.grading = Object.assign({}, root.grading, { kelvin: kelvin })
          colorQueue.enqueue([root.gradingCli, "set", "kelvin", String(kelvin)])
        }
      }

      ChoiceRow {
        caption: "Surfaces"
        options: [{ value: "glass", label: "Glass" }, { value: "solid", label: "Solid" }]
        value: Style.translucency.solid ? "solid" : "glass"
        onChanged: function(v) { if (v !== (Style.translucency.solid ? "solid" : "glass")) Quickshell.execDetached([root.glassScript, "set", v]) }
      }

      Repeater {
        model: root.shadersEveryday
        ShaderItem {}
      }

      // false color, the grid, simulation, cyberpunk: tools, folded until asked for
      PanelRow {
        visible: root.shadersTools.length > 0 && !(root.shaderActive !== null && root.shaderActive.tool)
        width: parent.width
        label: "Tools"
        trailing: root.toolsExpanded ? "^" : "+" + root.shadersTools.length
        onActivated: root.toolsExpanded = !root.toolsExpanded
      }

      Repeater {
        model: root.toolsShown ? root.shadersTools : []
        ShaderItem {}
      }
    }
  }

  // a shader's row: its own row turns it off, its variants open under it while it runs; a full-redraw one says so
  component ShaderItem: Column {
    id: shaderItem
    required property var modelData
    readonly property bool active: root.shaderName(root.shaders.current) === modelData.name
    width: parent ? parent.width : 0
    spacing: Style.spacing.xxs

    PanelRow {
      width: parent.width
      stateMarker: true
      on: shaderItem.active
      label: shaderItem.modelData.label
      trailing: shaderItem.modelData.cost === "frame" ? "[every frame]" : ""
      onActivated: colorQueue.enqueue(shaderItem.active ? [root.shaderScript, "off"] : [root.shaderScript, "set", shaderItem.modelData.name])
    }

    ButtonGroup {
      visible: shaderItem.active && shaderItem.modelData.variants.length > 0
      width: parent.width
      fill: true
      spacing: Style.spacing.xs
      options: shaderItem.modelData.variants
      value: shaderItem.active ? root.shaderVariant(root.shaders.current) : ""
      onChanged: function(v) { colorQueue.enqueue([root.shaderScript, "set", shaderItem.modelData.name + ":" + v]) }
    }
  }

  component CommandQueue: Process {
    id: queueProcess
    signal idle()
    property ProcessQueue queue: ProcessQueue {
      onRunItem: function (argv) { queueProcess.command = argv; queueProcess.running = true }
    }
    function enqueue(argv) { queue.enqueue(argv) }
    onExited: {
      queue.done()
      if (!queue.running) idle()
    }
  }

  // a caption naming the choice, then its chips, wrapping under themselves past the panel's width
  component ChoiceRow: Item {
    id: choice
    property string caption: ""
    property alias options: group.options
    property alias value: group.value
    // a choice of values (a mode, a rate, a scale) keeps their casing: units and the x in 3840x2160
    property alias upper: group.upper

    signal changed(string value)

    width: parent ? parent.width : 0
    implicitHeight: group.implicitHeight

    Label {
      id: choiceCaption
      // a caption past the column keeps a gap to its chips
      width: Math.max(Style.space(52), implicitWidth + Style.spacing.sm)
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      text: choice.caption
      dim: true
      caption: true
      font.capitalization: Font.AllUppercase
    }

    ButtonGroup {
      id: group
      anchors.left: choiceCaption.right
      anchors.right: parent.right
      spacing: Style.spacing.xs
      onChanged: function(v) { choice.changed(v) }
    }
  }
}
