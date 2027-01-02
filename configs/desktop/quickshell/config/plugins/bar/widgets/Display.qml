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
    console.assert(Util.isList(root.activeMonitors),
      "refreshAllBrightness: the monitors are no list", root.activeMonitors)
    console.assert(root.activeMonitors.length <= root.monitors.length,
      "refreshAllBrightness: a monitor that is not there", root.activeMonitors.length)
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
    console.assert(isFinite(pct), "applyBrightnessAll: no level", pct)
    pct = Math.max(1, Math.min(100, Math.round(pct)))
    root.brightnessPct = pct
    root.brightnessKnown = true
    root.brightnessPending = brightnessSet.running && pct === root.brightnessApplying ? -1 : pct
    console.assert(root.brightnessPct >= 1, "applyBrightnessAll: turns the monitors dark", root.brightnessPct)
    console.assert(root.brightnessPending >= 0 || brightnessSet.running, "applyBrightnessAll: the level is lost", pct)
    root.brightnessFlush()
  }

  function brightnessFlush() {
    if (brightnessSet.running || root.brightnessPending < 0)
      return
    console.assert(root.brightnessPending <= 100, "brightnessFlush: a level past full", root.brightnessPending)
    root.brightnessApplying = root.brightnessPending
    root.brightnessPending = -1
    console.assert(root.brightnessApplying >= 0, "brightnessFlush: sets no level", root.brightnessApplying)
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
  readonly property string gradingScript: Paths.toggle("toggle-color-grading.nu")
  readonly property string nightlightScript: Paths.toggle("toggle-nightlight.nu")
  readonly property string shaderScript: Paths.toggle("toggle-shader.nu")
  readonly property string glassScript: Paths.toggle("toggle-glass.nu")
  property var grading: ({ preset: "", default: "", nightlight: false, kelvin: 0, kelvinMin: 0, kelvinMax: 0, schedule: "off", presets: [] })
  property var shaders: ({ current: "off", shaders: [] })
  readonly property int kelvinStep: 100
  // one column for every row's caption, so the chips of the whole panel line up
  readonly property real captionWidth: Style.space(72)
  // the warmth a drag shows before its release sets it, -1 between drags
  property int kelvinDragged: -1

  readonly property var shaderActive: (root.shaders.shaders || []).find(s => s.name === root.shaderName(root.shaders.current)) || null

  // a full redraw every frame costs battery: said where it is picked
  function shaderOption(shader) {
    console.assert(!!shader.name, "shaderOption: no shader", shader)
    console.assert(shader.name !== "off", "shaderOption: a shader called like the choice for none")
    return { value: shader.name, label: String(shader.label), tooltip: String(shader.doc || ""),
      suffix: shader.cost === "frame" ? "every frame" : "" }
  }

  readonly property string shaderPicked: root.shaderActive !== null ? root.shaderActive.name : "off"

  function pickShader(name) {
    console.assert(name !== "", "pickShader: no shader named")
    console.assert(name === "off" || root.shaders.shaders.some(s => s.name === name), "pickShader: unknown shader", name)
    if (name === root.shaderPicked) return
    colorQueue.enqueue(name === "off" ? [root.shaderScript, "off"] : [root.shaderScript, "set", name])
  }

  function resetLook() {
    console.assert(root.lookEffects.length > 0, "resetLook: nothing to undo")
    console.assert(root.grading.default !== undefined, "resetLook: no preset to go back to")
    if (root.shaderActive !== null) colorQueue.enqueue([root.shaderScript, "off"])
    if (root.grading.nightlight === true) colorQueue.enqueue([root.nightlightScript, "off"])
    if (root.grading.preset && root.grading.preset !== "off" && root.grading.preset !== root.grading.default)
      colorQueue.enqueue([root.gradingScript, "set", root.grading.default])
  }

  function presetLabel(name) {
    console.assert(!!name, "presetLabel: no preset")
    console.assert(name !== "off", "presetLabel: off is no look to name")
    const p = (root.grading.presets || []).find(p => p.name === name)
    return p ? String(p.label) : name
  }

  // what the reset row undoes: night light, a preset other than off and the default, a shader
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
    console.assert(gradingProc.command[0] !== shaderProc.command[0],
      "refreshColor: reads one of the two twice", gradingProc.command)
    console.assert(gradingProc.command[1] === shaderProc.command[1],
      "refreshColor: one of the two would change the look", gradingProc.command)
    gradingProc.run()
    shaderProc.run()
  }

  // a press while one runs waits its turn rather than being dropped
  CommandQueue {
    id: colorQueue
    onIdle: root.refreshColor()
  }

  function shaderName(entry) {
    console.assert(typeof entry !== "object" || entry === null,
      "shaderName: takes a shader's entry, not its row", entry)
    const name = String(entry).split(":")[0]
    console.assert(!name.includes(":"), "shaderName: the variant is still on it", name)
    return name
  }
  function shaderVariant(entry) {
    console.assert(typeof entry !== "object" || entry === null,
      "shaderVariant: takes a shader's entry, not its row", entry)
    var i = String(entry).indexOf(":")
    console.assert(i < String(entry).length, "shaderVariant: reads past the entry", entry)
    return i < 0 ? "" : String(entry).substring(i + 1)
  }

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
      console.assert(typeof script === "string", "onChanged: takes a script's file name, not", script)
      console.assert(root.shaderScript.endsWith("/toggle-shader.nu"),
        "onChanged: listens for another script than it runs", root.shaderScript)
      if (["toggle-nightlight.nu", "toggle-color-grading.nu", "toggle-shader.nu"].indexOf(script) >= 0) root.refreshColor()
    }
  }

  // layout changes run through toggle-monitor-scale.nu one at a time, each reading the layout the last one left
  readonly property string monitorScript: Paths.toggle("toggle-monitor-scale.nu")

  CommandQueue {
    id: monitorQueue
    onIdle: monitorsProc.run()
  }

  function monitorRun(args) {
    console.assert(Array.isArray(args), "monitorRun: takes arguments, not", args)
    console.assert(args.every(arg => typeof arg === "string"), "monitorRun: an argument that is no text", args)
    monitorQueue.enqueue([root.monitorScript].concat(args))
  }

  function setMonitorLayout(name, action) {
    console.assert(name !== "", "setMonitorLayout: no monitor", action)
    console.assert(["extend", "off"].includes(action) || action.startsWith("mirror:"),
      "setMonitorLayout: no layout", name, action)
    if (action.indexOf("mirror:") === 0) root.monitorRun(["layout", name, "mirror", action.substring(7)])
    else root.monitorRun(["layout", name, action])
  }

  // as INTERNAL_PANEL in scripts/lib/platform.nu
  readonly property var internalMonitors: monitors.filter(function (m) { return /^(eDP|LVDS|DSI)-/.test(m.name) })
  readonly property var externalMonitors: monitors.filter(function (m) { return !root.internalMonitors.includes(m) })

  // the whole setup as toggle-monitor-scale.nu arrange leaves it, "" for any mix of its own
  readonly property string arrangement: {
    const internals = root.internalMonitors, externals = root.externalMonitors
    if (internals.length === 0 || externals.length === 0) return ""
    if (root.monitors.every(root.monitorActive)) return "extend"
    if (internals.every(root.monitorActive)) {
      if (externals.every(m => m.disabled)) return "internal"
      if (externals.every(m => !m.disabled && !root.monitorActive(m))) return "mirror"
    }
    return internals.every(m => m.disabled) && externals.every(root.monitorActive) ? "external" : ""
  }

  readonly property var monitorScales: [1, 1.25, 1.5, 1.666667, 2]

  // saved like mode and position: set persists the scale hyprland settled on
  function setMonitorScale(name, scale) {
    console.assert(name !== "", "setMonitorScale: no monitor", scale)
    console.assert(monitorScales.includes(scale), "setMonitorScale: no scale on offer", name, scale)
    root.monitorRun(["set", String(scale), name])
  }
  function setMonitorMode(name, mode) {
    console.assert(name !== "", "setMonitorMode: no monitor", mode)
    console.assert(mode.includes("@"), "setMonitorMode: a mode without its rate", name, mode)
    root.monitorRun(["mode", name, mode])
  }

  function setMonitorPosition(name, placement) {
    const parts = placement.split(":")
    console.assert(monitorRelations.some(relation => relation.value === parts[0]),
      "setMonitorPosition: no relation", placement)
    console.assert(parts.length === 2, "setMonitorPosition: no relation:monitor pair", placement)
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
    console.assert(!isNaN(Number(match[1])), "modeParse: no width", entry)
    console.assert(match.length === 4, "modeParse: wants a width, a height and a rate", entry)
    return { resolution: match[1] + "x" + match[2], area: Number(match[1]) * Number(match[2]), rate: String(Number(match[3])) }
  }

  function monitorModes(monitor) {
    console.assert(!!monitor, "monitorModes: no monitor")
    const modes = (monitor.availableModes || []).map(root.modeParse).filter(function (m) { return m !== null })
    console.assert(modes.length <= (monitor.availableModes || []).length,
      "monitorModes: a mode the monitor does not have", monitor.name)
    return modes
  }

  function monitorResolutions(monitor) {
    console.assert(!!monitor, "monitorResolutions: no monitor")
    const seen = {}
    const resolutions = root.monitorModes(monitor).filter(function (m) {
      if (seen[m.resolution]) return false
      seen[m.resolution] = true
      return true
    }).sort(function (a, b) { return b.area - a.area }).map(function (m) { return m.resolution })
    console.assert(new Set(resolutions).size === resolutions.length,
      "monitorResolutions: a resolution twice", resolutions)
    return resolutions
  }

  function monitorRates(monitor, resolution) {
    console.assert(resolution.includes("x"), "monitorRates: no resolution", resolution)
    const rates = []
    for (const m of root.monitorModes(monitor))
      if (m.resolution === resolution && rates.indexOf(m.rate) < 0) rates.push(m.rate)
    console.assert(new Set(rates).size === rates.length, "monitorRates: a rate twice", rates)
    return rates.sort(function (a, b) { return Number(b) - Number(a) })
  }

  function monitorActive(monitor) {
    console.assert(!!monitor, "monitorActive: no monitor")
    console.assert(Util.isPlainObject(monitor), "monitorActive: takes a monitor, not its name", monitor)
    return !monitor.disabled && (!monitor.mirrorOf || monitor.mirrorOf === "none")
  }

  // the layout's logical size, as toggle-monitor-scale.nu places it: mode over scale, axes swapped when turned
  function monitorLogicalSize(monitor) {
    console.assert(!!monitor, "monitorLogicalSize: no monitor")
    console.assert(!(monitor.transform > 7),
      "monitorLogicalSize: no transform wayland has", monitor.name, monitor.transform)
    const w = Math.round(monitor.width / monitor.scale)
    const h = Math.round(monitor.height / monitor.scale)
    return monitor.transform % 2 === 1 ? { w: h, h: w } : { w: w, h: h }
  }

  // "<relation>:<other>" when the monitor sits exactly where position <relation> <other> would put it
  function monitorPlacement(monitor) {
    console.assert(!!monitor, "monitorPlacement: no monitor")
    console.assert(root.monitorRelations.length === 4,
      "monitorPlacement: reads four relations, and there are", root.monitorRelations.length)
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
    console.assert(!!monitor, "monitorPlacementOptions: no monitor")
    const others = root.activeMonitors.filter(function (m) { return m.name !== monitor.name && root.monitorActive(m) })
    const opts = []
    for (const other of others)
      for (const relation of root.monitorRelations)
        opts.push({ value: relation.value + ":" + other.name, label: relation.label, suffix: others.length > 1 ? other.name : "" })

    console.assert(opts.length === others.length * root.monitorRelations.length,
      "monitorPlacementOptions: a place is left out", monitor.name)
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
      console.assert(event.name !== undefined, "onRawEvent: no hyprland event", event)
      console.assert(monitorsProc.command.includes("all"),
        "onRawEvent: a disabled monitor would leave the list", monitorsProc.command)
      if (event.name === "monitoradded" || event.name === "monitorremoved") monitorsProc.run()
    }
  }

  Component.onCompleted: {
    monitorsProc.run()
    root.refreshColor()
  }

  // read with the panel closed too: the bar's glyph marks it, a forgotten one empties the battery
  ToggleState {
    id: keepAwake
    script: "toggle-keep-awake.nu"
  }
  readonly property bool keptAwake: keepAwake.state === "on"

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\u{f0379}"
    active: root.keptAwake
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

      ChoiceRow {
        visible: root.internalMonitors.length > 0 && root.externalMonitors.length > 0
        caption: "Screens"
        options: [{ value: "extend", label: "Extend" }, { value: "mirror", label: "Mirror" },
          { value: "external", label: "External only" }, { value: "internal", label: "Notebook only" }]
        value: root.arrangement
        onChanged: function(v) { if (v !== root.arrangement) root.monitorRun(["arrange", v]) }
      }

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

      // the toggle's systemd inhibitor holds sleep and hypridle's dim, lock and screens off; a closed lid still suspends
      PanelRow {
        width: parent.width
        label: "Keep on"
        trailing: root.keptAwake ? "until turned off" : "no dim, lock or sleep"
        stateMarker: true
        on: root.keptAwake
        onActivated: Quickshell.execDetached([keepAwake.path, "toggle"])
      }

      PanelSeparator {}
      PanelSectionHeader { text: "Look" }

      // one choice a row, each caption naming what its chips change
      ChoiceRow {
        caption: "Surfaces"
        options: [{ value: "glass", label: "Glass" }, { value: "solid", label: "Solid" }]
        value: Style.translucency.solid ? "solid" : "glass"
        onChanged: function(v) { if (v !== value) Quickshell.execDetached([root.glassScript, "set", v]) }
      }

      ChoiceRow {
        visible: options.length > 0
        caption: "Grading"
        options: (root.grading.presets || []).map(p => ({ value: p.name, label: String(p.label) }))
        value: root.grading.preset
        onChanged: function(v) { if (v !== root.grading.preset) colorQueue.enqueue([root.gradingScript, "set", v]) }
      }

      ChoiceRow {
        caption: "Night"
        options: [{ value: "off", label: "Off" }, { value: "on", label: "On",
          suffix: root.grading.schedule && root.grading.schedule !== "off" ? String(root.grading.schedule) : "" }]
        value: root.grading.nightlight === true ? "on" : "off"
        onChanged: function(v) { if (v !== value) colorQueue.enqueue([root.nightlightScript, v]) }
      }

      // lower is warmer; set on release, the whitepoint is the warmer of this and the preset's
      Fader {
        visible: root.grading.nightlight === true && root.grading.kelvinMax > root.grading.kelvinMin
        x: root.captionWidth
        width: parent.width - x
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

      // the screen runs one shader at a time
      ChoiceRow {
        caption: "Effect"
        value: root.shaderPicked
        onChanged: function(v) { root.pickShader(v) }
        options: [{ value: "off", label: "Off" }].concat((root.shaders.shaders || []).map(root.shaderOption))
      }

      ChoiceRow {
        visible: options.length > 0
        caption: "Type"
        options: root.shaderActive !== null ? root.shaderActive.variants : []
        value: root.shaderVariant(root.shaders.current)
        onChanged: function(v) { if (v !== value) colorQueue.enqueue([root.shaderScript, "set", root.shaderActive.name + ":" + v]) }
      }

      // every look effect undone at once
      PanelRow {
        visible: root.lookEffects.length > 0
        width: parent.width
        label: "Reset look"
        // a count: the names would push the label out, and the chips above mark them
        trailing: String(root.lookEffects.length)
        onActivated: root.resetLook()
      }
    }
  }

  component CommandQueue: Process {
    id: queueProcess
    signal idle()
    property ProcessQueue queue: ProcessQueue {
      onRunItem: function (argv) { queueProcess.command = argv; queueProcess.running = true }
    }
    function enqueue(argv) {
      console.assert(Array.isArray(argv), "enqueue: takes a command's arguments, not", argv)
      console.assert(argv.length > 1, "enqueue: a script without its verb", argv)
      queue.enqueue(argv)
    }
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
      // a caption past the column keeps a gap to its chips; beside the first line where they wrap
      width: Math.max(root.captionWidth, implicitWidth + Style.spacing.sm)
      height: Style.row.control
      verticalAlignment: Text.AlignVCenter
      anchors.left: parent.left
      anchors.top: parent.top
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
