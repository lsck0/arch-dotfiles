pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  readonly property bool connected: ObsProcess.connected
  readonly property string errorText: ObsProcess.errorText
  // obs-status.nu's session; a key it leaves out, and every key while disconnected, takes the value here
  readonly property var sessionEmpty: ({
    streaming: false, streamReconnecting: false, recording: false, recordPaused: false, streamSeconds: 0,
    recordSeconds: 0, streamBytes: 0, recordBytes: 0, congestion: 0, droppedFrames: 0, dropPct: 0, fps: 0, cpu: 0,
    freeDiskMb: 0, renderSkipped: 0, renderTotal: 0, encoderSkipped: 0, encoderTotal: 0,
    scene: "", scenes: [], layout: null
  })
  property var session: sessionEmpty
  property real sampleMs: 0
  property real bitrateKbps: 0
  property real recordKbps: 0
  readonly property real diskSecondsLeft: recordKbps > 0 ? (session.freeDiskMb * 1024 * 8) / recordKbps : 0
  readonly property bool active: session.streaming || session.recording
  property var bitrateHist: []
  readonly property color stateColor: degraded || faulted ? Colors.warn
    : session.streaming ? Colors.live : session.recording ? Colors.capturing : Colors.muted
  // stateColor is a stroke colour at 3:1; labels take its text form
  readonly property color stateText: Colors.textFor(stateColor)
  readonly property real dropPctWarn: 1
  readonly property real congestionWarn: 0.3
  readonly property int diskSecondsWarn: 60 * 60
  readonly property int diskSecondsUrgent: 10 * 60
  readonly property bool degraded: session.streamReconnecting || session.dropPct >= dropPctWarn || session.congestion >= congestionWarn
  readonly property bool faulted: obsSeen && !connected && errorText !== ""
  readonly property bool obsSeen: ObsProcess.running
  // the inputs obs-status.nu reports, in its order: Mic, Desktop, Game, then each app capture by name
  readonly property var mixerInputs: connected ? Object.keys(ObsProcess.inputVolumes)
    .concat(Object.keys(ObsProcess.inputMutes).filter(k => ObsProcess.inputVolumes[k] === undefined)) : []
  readonly property int mixerShownMax: 4
  property bool mixerShowAll: false
  readonly property var mixerShown: mixerShowAll ? mixerInputs : mixerInputs.slice(0, mixerShownMax)
  // a degraded stream says so in the label too, not only by turning from the live to the warn colour
  readonly property string sessionLabel: session.streamReconnecting ? "RECONNECTING"
    : (session.streaming && session.recording ? "LIVE+REC"
      : session.streaming ? "LIVE"
      : session.recording ? (session.recordPaused ? "REC PAUSED" : "REC") : "") + (session.streaming && degraded ? " !" : "")

  // the stream layout's state, null on a collection without it; a paused timer has no endMs
  readonly property var layout: session.layout
  readonly property var layoutTimer: layout ? layout.timer : null
  readonly property bool layoutPaused: layoutTimer !== null && layoutTimer.endMs === null
  property real layoutNowMs: 0
  readonly property real layoutLeftS: !layoutTimer ? 0
    : Math.ceil(Math.max(0, layoutPaused ? layoutTimer.leftMs : layoutTimer.endMs - layoutNowMs) / 1000)

  // the timers keep a padded minute (05:03), so the pill does not widen at 10:00
  function clock(seconds) {
    console.assert(typeof seconds === "number", "clock: takes seconds, not", seconds)
    var c = Util.clock(seconds)
    console.assert(c.includes(":"), "clock: a time without its minutes", c)
    return c.length === 4 ? "0" + c : c
  }

  function mibText(mib) {
    console.assert(typeof mib !== "object" || mib === null, "mibText: takes one size, not", mib)
    console.assert(Util.bytesPerMib < Util.bytesPerGib, "mibText: the units are swapped", Util.bytesPerMib)
    return Util.bytes((Number(mib) || 0) * Util.bytesPerMib)
  }

  function skippedColor(skipped, total) {
    console.assert(typeof skipped === "number", "skippedColor: takes a count of frames, not", skipped)
    console.assert(typeof total === "number", "skippedColor: takes a count of frames, not", total)
    return total > 0 && skipped / total >= 0.01 ? Colors.warnText : Colors.menu.text
  }

  // the session as ObsProcess read it; the rates and histories are this widget's own
  function apply(payload) {
    console.assert(Util.isPlainObject(payload), "apply: takes a status, not", payload)
    if (payload.connected !== true) {
      session = sessionEmpty
      sampleMs = 0
      bitrateKbps = 0
      recordKbps = 0
      return
    }

    const next = {}

    for (const key in sessionEmpty) {
      const empty = sessionEmpty[key]
      next[key] = typeof empty === "boolean" ? payload[key] === true
        : typeof empty === "number" ? Number(payload[key]) || 0 : payload[key] ?? empty
    }

    const previous = session
    const nowMs = Date.now()
    const deltaS = sampleMs > 0 ? (nowMs - sampleMs) / 1000 : 0

    // a counter that restarted, or a sample right after the last, keeps the rate shown
    function rate(key, shown) {
      console.assert(typeof next[key] === "number", "rate: no counter", key)
      console.assert(shown >= 0, "rate: a rate below none", key, shown)
      const grown = next[key] - previous[key]
      return grown >= 0 && deltaS > 0.2 ? grown * 8 / 1000 / deltaS : shown
    }

    console.assert(Object.keys(next).length === Object.keys(sessionEmpty).length, "apply: a field is left out")
    session = next
    sampleMs = nowMs
    bitrateKbps = next.streaming ? rate("streamBytes", bitrateKbps) : 0
    if (!next.recording) recordKbps = 0
    else if (!next.recordPaused) recordKbps = rate("recordBytes", recordKbps)
    bitrateHist = Util.historyPush(bitrateHist, next.streaming ? bitrateKbps : recordKbps)
  }

  // OBS volume is an amplitude multiplier, so its dB is 20 log10, not the 60 log10 of a pipewire cubic volume
  function mulText(mul) {
    console.assert(typeof mul === "number", "mulText: takes a multiplier, not", mul)
    console.assert(!isNaN(mul), "mulText: no multiplier")
    return Math.round(mul * 100) + "% " + (mul > 0 ? (20 * Math.log(mul) / Math.LN10).toFixed(1) : "-inf") + " dB"
  }

  function layoutSend(change) {
    console.assert(Util.isPlainObject(change), "layoutSend: takes a change, not", change)
    console.assert(root.layout !== null, "layoutSend: this collection has no layout")
    ObsProcess.send(Object.assign({ "cmd": "layout" }, change))
  }

  // a text of the layout: sent on enter or when the field is left, then shown as obs-status.nu stored it
  component LayoutField: Row {
    id: field
    property string caption: ""
    property string stored: ""
    property var draft: null
    signal entered(string text)

    width: parent.width
    spacing: Style.spacing.xs

    Connections {
      target: root
      function onSessionChanged() {
        console.assert(field.caption !== "", "onSessionChanged: a field without its name")
        console.assert(typeof field.stored === "string", "onSessionChanged: no text stored for", field.caption)
        if (!input.activeFocus) field.draft = null
      }
    }

    Label {
      width: Style.space(72)
      anchors.verticalCenter: parent.verticalCenter
      text: field.caption
      dim: true
      caption: true
      font.capitalization: Font.AllUppercase
    }

    TextField {
      id: input
      width: parent.width - Style.space(72) - field.spacing
      maximumLength: 80
      onTextEdited: field.draft = text
      onEditingFinished: if (field.draft !== null && field.draft !== field.stored) field.entered(field.draft)

      Binding on text {
        value: field.draft ?? field.stored
      }
    }
  }

  moduleName: "obs"
  barPriority: 35

  hoverPanel: true

  hoverFill: true
  visible: connected || faulted
  implicitWidth: trigger.implicitWidth + Style.bar.itemPaddingX * 2

  Component.onCompleted: apply(ObsProcess.status)

  Connections {
    target: ObsProcess
    function onStatusRead(payload) {
      console.assert(typeof payload.connected === "boolean",
        "onStatusRead: a status that does not say whether it is connected")
      root.apply(payload)
      console.assert(payload.connected || root.sampleMs === 0,
        "onStatusRead: the last session's numbers stay", root.sampleMs)
    }
  }

  Row {
    id: trigger
    anchors.centerIn: parent
    spacing: Style.spacing.xs

    Rectangle {
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(8)
      height: width
      color: root.stateColor
      layer.enabled: Style.fx.glow > 0 && root.active

      layer.effect: Glow {
        shadowColor: root.stateColor
      }
    }

    Label {
      anchors.verticalCenter: parent.verticalCenter
      text: root.faulted ? "OBS !" : root.sessionLabel || "OBS"
      color: root.active || root.faulted ? root.stateText : Colors.textDim
      caption: true
      font.bold: root.active
      layer.enabled: Style.fx.glow > 0 && root.active

      layer.effect: Glow {
        shadowColor: root.stateColor
      }
    }

    Label {
      anchors.verticalCenter: parent.verticalCenter
      visible: root.active
      text: root.clock(root.session.streaming ? root.session.streamSeconds : root.session.recordSeconds)
      dim: true
      highlighted: root.hovered
      caption: true
    }
  }

  Timer {
    interval: 250
    repeat: true
    triggeredOnStart: true
    running: obsPanel.shown && root.layoutTimer !== null && !root.layoutPaused
    onTriggered: root.layoutNowMs = Date.now()
  }

  HoverPanel {
    id: obsPanel
    anchorWidget: root
    title: "OBS"
    implicitWidth: Style.panelWidth.normal
    onShownChanged: if (!shown) root.mixerShowAll = false

    Column {
      id: body
      width: parent.width
      spacing: Style.spacing.sm

      Item {
        width: parent.width
        visible: root.connected
        implicitHeight: Math.max(obsHero.implicitHeight, obsMeta.implicitHeight)
        height: implicitHeight

        Hero {
          id: obsHero
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          value: String(root.session.streaming ? Math.round(root.bitrateKbps)
            : root.session.recording ? Math.round(root.recordKbps) : root.session.fps.toFixed(0))
          unit: root.active ? "kbps" : "fps"
          color: root.active ? root.stateColor : Colors.accent
          live: true
        }

        Column {
          id: obsMeta
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          width: parent.width * 0.5
          spacing: Style.spacing.xxs

          Label {
            width: parent.width
            horizontalAlignment: Text.AlignRight
            text: root.sessionLabel || "IDLE"
            color: root.active ? root.stateText : Colors.textDim
            caption: true
            font.bold: true
            font.capitalization: Font.AllUppercase
            font.letterSpacing: Style.labelTracking
          }

          Label {
            width: parent.width
            horizontalAlignment: Text.AlignRight
            visible: root.active
            text: root.clock(root.session.streaming ? root.session.streamSeconds : root.session.recordSeconds)
            dim: true
            caption: true
            font.letterSpacing: Style.displayTracking
          }
        }
      }

      Sparkline {
        width: parent.width
        height: Style.space(34)
        visible: root.active && root.bitrateHist.length > 1
        values: root.bitrateHist
        minValue: 0
        maxValue: 0
        color: root.stateColor
      }

      Rectangle {
        width: parent.width
        height: faultText.implicitHeight + Style.spacing.xs * 2
        visible: root.errorText !== ""
        color: Util.alpha(Colors.warn, Style.tintFillAlpha)

        Label {
          id: faultText
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.leftMargin: Style.spacing.sm
          anchors.rightMargin: Style.spacing.sm
          anchors.verticalCenter: parent.verticalCenter
          wrapMode: Text.Wrap
          text: root.errorText
          color: Colors.textOnFill(Colors.warn, Util.alpha(Colors.warn, Style.tintFillAlpha))
          caption: true
        }
      }

      // everything below reads a live connection; the session is empty without one, so no row inside asks again
      Column {
        width: parent.width
        spacing: Style.spacing.sm
        visible: root.connected

        Row {
          width: parent.width
          spacing: Style.spacing.xs

          ActionButton {
            id: streamButton
            iconText: root.session.streaming ? "\u{f1721}" : "\u{f1720}" // md-broadcast_off / md-broadcast
            text: root.session.streaming ? "Stop" : "Go live"
            foreground: root.session.streaming ? Colors.live : Colors.menu.text
            danger: root.session.streaming
            confirm: root.session.streaming
            onClicked: ObsProcess.send({ "cmd": "toggleStream" })
          }

          ActionButton {
            id: recordButton
            iconText: root.session.recording ? "\u{f04db}" : "\u{f044a}" // md-stop / md-record
            text: root.session.recording ? "Stop rec" : "Record"
            foreground: root.session.recording ? Colors.capturing : Colors.menu.text
            danger: root.session.recording
            confirm: root.session.recording
            onClicked: ObsProcess.send({ "cmd": "toggleRecord" })
          }

          ActionButton {
            enabled: root.session.recording
            iconText: root.session.recordPaused ? "\u{f040a}" : "\u{f03e4}" // md-play / md-pause
            text: root.session.recordPaused ? "Resume" : "Pause"
            foreground: root.session.recordPaused ? Colors.capturing : Colors.menu.text
            onClicked: if (root.session.recording) ObsProcess.send({ "cmd": "toggleRecordPause" })
          }
        }

        KeyHints {
          width: parent.width
          visible: streamButton.armed || recordButton.armed
          hints: [["Y/ENTER", streamButton.armed ? "end stream" : "stop recording"], ["N/ESC", "keep"]]
        }

        PanelSeparator {}
        PanelSectionHeader { text: "Scenes" }

        Flow {
          width: parent.width
          spacing: Style.spacing.xs

          Repeater {
            model: root.session.scenes

            delegate: Button {
              variant: "chip"
              focusable: true
              required property string modelData

              text: modelData
              upper: false
              selected: modelData === root.session.scene
              onClicked: if (!selected) ObsProcess.send({ "cmd": "setScene", "scene": modelData })
            }
          }
        }

        Label {
          width: parent.width
          visible: root.session.scenes.length === 0
          text: "> NO SCENES"
          dim: true
          caption: true
        }

        PanelSeparator { visible: root.layout !== null }

        Column {
          width: parent.width
          spacing: Style.spacing.xs
          visible: root.layout !== null

          PanelSectionHeader { text: "Layout" }

          StatRow {
            label: "Timer"
            value: root.layoutTimer ? root.clock(root.layoutLeftS) + (root.layoutPaused ? " paused" : "") : "--"
          }

          Row {
            width: parent.width
            spacing: Style.spacing.xs

            TextField {
              id: minutesInput
              width: (parent.width - Style.spacing.xs * 2) / 3
              text: "5"
              inputMethodHints: Qt.ImhDigitsOnly
              validator: IntValidator { bottom: 1; top: 600 }
              onAccepted: startButton.clicked()
            }

            ActionButton {
              id: startButton
              text: "Start min"
              enabled: minutesInput.acceptableInput
              onClicked: root.layoutSend({ "timer": "start", "minutes": Number(minutesInput.text) })
            }

            ActionButton {
              text: "Hide"
              enabled: root.layoutTimer !== null
              onClicked: root.layoutSend({ "timer": "hide" })
            }
          }

          Row {
            width: parent.width
            spacing: Style.spacing.xs

            ActionButton {
              text: root.layoutPaused ? "Resume" : "Pause"
              enabled: root.layoutTimer !== null
              onClicked: root.layoutSend({ "timer": "pause" })
            }

            ActionButton {
              text: "-1 min"
              enabled: root.layoutTimer !== null
              onClicked: root.layoutSend({ "timer": "move", "minutes": -1 })
            }

            ActionButton {
              text: "+1 min"
              enabled: root.layoutTimer !== null
              onClicked: root.layoutSend({ "timer": "move", "minutes": 1 })
            }
          }

          LayoutField {
            caption: "Title"
            stored: root.layout ? root.layout.subject : ""
            onEntered: function(text) { root.layoutSend({ "subject": text }) }
          }

          LayoutField {
            caption: "Twitch"
            stored: root.layout ? root.layout.channel : ""
            onEntered: function(text) { root.layoutSend({ "channel": text }) }
          }
        }

        PanelSeparator { visible: root.mixerInputs.length > 0 }
        PanelSectionHeader { visible: root.mixerInputs.length > 0; text: "Mixer" }

        Repeater {
          model: root.mixerShown

          delegate: Fader {
            id: input
            required property string modelData
            readonly property var mul: ObsProcess.inputVolumes[modelData]
            readonly property bool mic: modelData === "Mic"

            width: body.width
            caption: modelData
            captionWidth: Style.space(72)
            value: Math.min(1, Number(mul) || 0)
            muted: ObsProcess.inputMutes[modelData] === true
            glyph: mic ? "\u{f036c}" : "\u{f057e}"
            mutedGlyph: mic ? "\u{f036d}" : "\u{f075f}"
            readoutText: mul === undefined ? "--" : root.mulText(Number(mul) || 0)
            readoutWidest: "100% +00.0 dB"
            onMoved: function(v) { ObsProcess.setInputVolume(input.modelData, v) }
            onMuteToggled: ObsProcess.send({ "cmd": "toggleMute", "source": input.modelData })
          }
        }

        PanelRow {
          visible: root.mixerShown.length < root.mixerInputs.length
          width: body.width
          label: "All inputs"
          trailing: "+" + (root.mixerInputs.length - root.mixerShown.length)
          onActivated: root.mixerShowAll = true
        }

        PanelSeparator {}
        PanelSectionHeader { text: "Health" }
        StatRow { visible: root.active; label: "Output FPS"; value: root.session.fps.toFixed(1) }
        StatRow { label: "OBS CPU"; value: root.session.cpu.toFixed(1) + "%" }

        StatRow {
          visible: root.session.streaming
          label: "Congestion"
          value: Math.round(root.session.congestion * 100) + "%"
          valueColor: root.session.congestion >= root.congestionWarn ? Colors.warnText : Colors.menu.text
        }

        StatRow {
          visible: root.session.streaming && root.session.droppedFrames > 0
          label: "Dropped frames"
          value: root.session.droppedFrames + " (" + root.session.dropPct.toFixed(2) + "%)"
          valueColor: root.session.dropPct >= root.dropPctWarn ? Colors.warnText : Colors.menu.text
        }

        StatRow {
          visible: root.session.renderSkipped > 0
          label: "Skipped rendering"
          value: root.session.renderSkipped + "/" + root.session.renderTotal
          valueColor: root.skippedColor(root.session.renderSkipped, root.session.renderTotal)
        }

        StatRow {
          visible: root.session.encoderSkipped > 0
          label: "Skipped encoding"
          value: root.session.encoderSkipped + "/" + root.session.encoderTotal
          valueColor: root.skippedColor(root.session.encoderSkipped, root.session.encoderTotal)
        }

        PanelSeparator {}
        PanelSectionHeader { text: "Recording" }
        StatRow { visible: root.session.streaming && root.session.recording; label: "Elapsed"; value: root.clock(root.session.recordSeconds) }
        StatRow { visible: root.session.streaming && root.session.recording; label: "Bitrate"; value: Math.round(root.recordKbps) + " kbps" }
        StatRow { label: "Disk free"; value: root.mibText(root.session.freeDiskMb) }

        StatRow {
          visible: root.session.recording && root.diskSecondsLeft > 0
          label: "Time left on disk"
          value: Util.span(root.diskSecondsLeft / 60)
          valueColor: root.diskSecondsLeft < root.diskSecondsUrgent ? Colors.urgentText
            : root.diskSecondsLeft < root.diskSecondsWarn ? Colors.warnText : Colors.menu.text
        }
      }
    }
  }
}
