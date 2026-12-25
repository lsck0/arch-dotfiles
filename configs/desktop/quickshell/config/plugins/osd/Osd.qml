pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.Commons
import qs.Ui
import "OsdModel.js" as OsdModel

Item {
  id: root

  property bool opened: false
  property string icon: ""
  property string message: ""
  property int value: 0
  property int maxValue: 100
  property bool hasProgress: true
  property int duration: OsdModel.DURATION_DEFAULT_MS
  property var lines: []
  property int typedChars: 0
  readonly property bool logMode: lines.length > 0
  readonly property int logChars: lines.join("").length
  readonly property int typeStepMs: 12
  readonly property int logDurationMs: 2400

  signal launchGlitch()
  readonly property bool launching: !hasProgress && duration === 0 && message !== "" && !logMode

  readonly property int pad: Style.space(16)
  readonly property int gap: Style.space(16)
  readonly property int messageGap: Math.round(root.gap * 2 / 3)
  readonly property int barWidth: Style.space(142)
  readonly property int maxMessageWidth: Style.space(190)
  readonly property int borderWidth: Style.surface.borderWidth

  readonly property int iconInkWidth: Math.ceil(iconMetrics.tightBoundingRect.width)
  readonly property int iconWidth: root.hasProgress
    ? Math.max(root.iconInkWidth, Math.ceil(widestIconMetrics.tightBoundingRect.width))
    : root.iconInkWidth
  readonly property int valueWidth: Math.ceil(Math.max(valueMetrics.advanceWidth, messageMetrics.advanceWidth))
  readonly property int messageWidth: Math.min(Math.ceil(messageMetrics.advanceWidth), root.maxMessageWidth)
  readonly property int logWidth: Math.ceil(logMetrics.advanceWidth)
  readonly property int contentWidth: root.logMode ? root.logWidth : root.hasProgress
    ? root.iconWidth + root.gap + root.barWidth + root.gap + root.valueWidth
    : (root.message === "" ? root.iconWidth : root.iconWidth + root.messageGap + root.messageWidth)

  function show(payload) {
    var next = OsdModel.stateFor(payload)
    console.assert(next.value <= next.maxValue, "show: the bar runs past its end", next.value)
    console.assert(next.value >= 0, "show: the bar runs left of its start", next.value)
    console.assert(next.maxValue > 0, "show: the bar divides by nothing", next.maxValue)
    console.assert(next.icon !== "", "show: a card without its icon")
    maxValue = next.maxValue
    hasProgress = next.hasProgress
    value = next.value
    message = next.message
    icon = next.icon
    duration = next.duration
    lines = []
    opened = true
    if (duration > 0) hideTimer.restart()
    else hideTimer.stop()
    // the launcher's close is a separate ipc call that can overtake this present; never outlive its own timeout
    if (root.launching) launchCeiling.restart()
    else launchCeiling.stop()
    if (root.launching) Qt.callLater(root.launchGlitch)
    console.assert(!root.logMode, "show: the last log still covers the card", lines.length)
    console.assert(!hideTimer.running || duration > 0, "show: a card meant to stay is hidden", duration)
    console.assert(!launchCeiling.running || !hideTimer.running, "show: two timers close one card", duration)
  }

  function log(logLines, rawDuration) {
    lines = (logLines || []).map(function(l) { return String(l) })
    typedChars = Style.motion.enabled ? 0 : logChars
    console.assert(lines.length === (logLines || []).length, "log: a line of the log is lost", lines.length)
    console.assert(typedChars <= logChars, "log: more typed than there is", typedChars)
    duration = rawDuration === undefined ? logDurationMs : Math.max(0, Number(rawDuration) || 0)
    opened = true
    if (typedChars < logChars) typer.restart()
    if (duration > 0) hideTimer.restart()
    else hideTimer.stop()
    console.assert(duration >= 0, "log: a negative duration", duration)
    console.assert(duration > 0 || !hideTimer.running, "log: a log meant to stay is hidden", duration)
    console.assert(typedChars === logChars || typer.running, "log: the text stops half typed", typedChars)
  }

  function typedLine(i) {
    if (i < 0 || i >= lines.length) return ""
    var before = 0
    for (let k = 0; k < i; k++) before += lines[k].length
    const typed = lines[i].substring(0, Math.max(0, typedChars - before))
    console.assert(before >= 0, "typedLine: a line starts before the first", before)
    console.assert(typed.length <= lines[i].length, "typedLine: more typed than the line holds", typed.length)
    return typed
  }

  function hex(c) {
    const shown = String(c).substring(0, 7)
    console.assert(/^#[0-9a-f]{6}$/i.test(shown), "hex: a colour with alpha shows its alpha first", shown)
    return shown
  }

  Connections {
    target: Colors

    function onPaletteSynced(p) {
      console.assert(!!p.verdict, "onPaletteSynced: the palette comes without its verdict")
      root.log(["> SYNC PALETTE", "  bg " + root.hex(p.background) + " :: acc " + root.hex(p.accent), "  " + p.verdict])
    }
  }

  Timer {
    id: typer
    interval: root.typeStepMs
    repeat: true

    onTriggered: {
      root.typedChars++
      if (root.typedChars >= root.logChars) stop()
    }
  }

  BootIn { id: boot; active: root.opened; title: root.launching ? root.message : "" }

  // "ok", or what is wrong with the payload
  function open(payloadJson) {
    var p
    try {
      p = JSON.parse(payloadJson || "{}")
    } catch (e) {
      return "bad payload: " + e.message
    }
    if (!Util.isPlainObject(p)) return "payload is no json object"
    if (Array.isArray(p.lines)) {
      console.assert(root.typeStepMs > 0, "open: the typing never advances", root.typeStepMs)
      root.log(p.lines, p.duration)
      return "ok"
    }
    if (p.message === undefined && p.value === undefined) return "payload has no lines, message or value"
    console.assert(!Array.isArray(p.lines), "open: a log is shown as a card")
    root.show(p)
    return "ok"
  }

  function close() { opened = false }

  Timer {
    id: hideTimer
    interval: root.duration
    onTriggered: root.opened = false
  }

  Timer {
    id: launchCeiling
    interval: 15000
    onTriggered: if (root.launching) root.opened = false
  }

  TextMetrics {
    id: messageMetrics
    font.family: Style.font.family
    font.bold: true
    font.pixelSize: Style.font.title
    text: root.message
  }

  TextMetrics {
    id: logMetrics
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    text: root.lines.reduce(function(a, b) { return b.length > a.length ? b : a }, "")
  }

  TextMetrics {
    id: valueMetrics
    font: messageMetrics.font
    text: "100%"
  }

  TextMetrics {
    id: iconMetrics
    font.family: Style.font.iconFamily
    font.pixelSize: Style.font.displayLarge
    text: root.icon
  }

  TextMetrics {
    id: widestIconMetrics
    font: iconMetrics.font
    text: OsdModel.widestIcon
  }

  IpcHandler {
    target: "osd"

    function present(payloadJson: string): string {
      var answer = root.open(payloadJson)
      console.assert(answer !== "", "present: a refusal without its reason")
      console.assert(answer !== "ok" || root.opened, "present: the launcher hears ok for a card that is not shown")
      if (answer !== "ok") console.warn("osd:", answer)
      return answer
    }

    function close(): string { root.close(); return "ok" }
  }

  Variants {
    model: Quickshell.screens

    PanelWindow {
      required property var modelData
      screen: modelData

      readonly property bool onFocusedMonitor: {
        var mine = Hyprland.monitorFor(modelData)
        var focused = Hyprland.focusedMonitor
        if (!mine || !focused) return true
        return mine.name === focused.name
      }

      visible: (root.opened || boot.progress > 0) && onFocusedMonitor
      anchors { top: true; bottom: true; left: true; right: true }
      color: "transparent"
      WlrLayershell.namespace: "quickshell-osd"
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
      exclusionMode: ExclusionMode.Ignore
      mask: Region {}

      GlassCard {
        id: card
        readonly property int logHeight: root.lines.length * Math.ceil(logMetrics.height)
        readonly property int chromeWidth: root.borderWidth * 2 + root.pad * 2
        // a long log line elides instead of pushing the card past the screen edges
        readonly property int contentWidthMax: Math.max(0, parent.width - root.gap * 2 - chromeWidth)
        width: chromeWidth + Math.min(root.contentWidth, contentWidthMax)
        height: root.borderWidth * 2 + root.pad * 2 + (root.logMode ? logHeight : Style.font.displayLarge)
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Style.space(67)
        opacity: boot.progress
        transform: Translate { y: (1 - boot.progress) * Style.motion.travel }
        Behavior on width {
          enabled: root.opened && boot.progress >= 1
          NumberAnimation { duration: Style.motion.base; easing.type: Easing.BezierSpline; easing.bezierCurve: Style.motion.enter }
        }
        Behavior on height {
          enabled: root.opened && boot.progress >= 1
          NumberAnimation { duration: Style.motion.base; easing.type: Easing.BezierSpline; easing.bezierCurve: Style.motion.enter }
        }

        Column {
          visible: root.logMode
          anchors.fill: parent
          anchors.margins: root.borderWidth + root.pad

          Repeater {
            model: root.lines.length

            Label {
              required property int index
              width: parent.width
              text: root.typedLine(index)
              color: index === 0 ? Colors.accentText : Colors.popups.text
              font: logMetrics.font
              elide: Text.ElideRight
            }
          }
        }

        Row {
          visible: !root.logMode
          anchors.fill: parent
          anchors.margins: root.borderWidth + root.pad
          spacing: root.hasProgress ? root.gap : root.messageGap

          Item {
            width: root.iconWidth
            height: parent.height

            Label {
              x: Math.round((root.iconWidth - root.iconInkWidth) / 2 - iconMetrics.tightBoundingRect.x)
              anchors.verticalCenter: parent.verticalCenter
              text: root.icon
              font: iconMetrics.font
              color: root.launching ? Colors.accentText : Colors.popups.text
            }
          }

          BarGauge {
            visible: root.hasProgress
            anchors.verticalCenter: parent.verticalCenter
            width: root.barWidth
            height: Math.max(Style.space(6), Style.spacing.xs)
            segments: 20
            value: root.maxValue > 0 ? root.value / root.maxValue : 0
            color: Colors.popups.text
          }

          Label {
            visible: root.message !== ""
            width: root.hasProgress ? root.valueWidth : root.messageWidth
            horizontalAlignment: root.hasProgress ? Text.AlignRight : Text.AlignLeft
            anchors.verticalCenter: parent.verticalCenter
            text: root.launching ? root.message.substring(0, boot.typed) : root.message
            font: messageMetrics.font
            color: Colors.popups.text
            elide: Text.ElideRight
            maximumLineCount: 1
            style: Style.fx.glow > 0 ? Text.Outline : Text.Normal
            styleColor: Util.alpha(Style.fx.glowColor, Style.fx.glowOutlineAlpha)
          }

          BlinkCaret {
            visible: root.launching
            anchors.verticalCenter: parent.verticalCenter
            prompt: true
            size: Style.font.title
            running: root.opened
          }
        }
      }

      Glitch {
        id: launchGlitch
        anchors.fill: card
        source: card
      }

      Connections {
        target: root
        function onLaunchGlitch() { launchGlitch.play() }
      }
    }
  }
}
