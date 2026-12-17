pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Ui

// network and disk speed tests: one overlay, the summon payload's mode ("disk") picks the script and labels
Item {
  id: root

  property bool opened: false
  property bool disk: false
  property var readings: ({})
  property string error: ""
  property bool wanted: false
  property bool queued: false
  // the requested mode; disk follows it only when a run starts, so labels always match the running script
  property bool nextDisk: false

  readonly property string unit: disk ? "MB/s" : "Mbps"
  readonly property var scaleStops: disk ? [500, 1000, 2500, 5000, 10000, 15000] : [100, 250, 500, 1000, 2500, 5000, 10000]
  property real fullScale: scaleStops[0]
  readonly property real leftValue: Number(disk ? readings.read : readings.down) || 0
  readonly property real rightValue: Number(disk ? readings.write : readings.up) || 0
  // the second reading starts once the first is done
  readonly property bool rightStarted: (disk ? readings.write : readings.up) !== undefined
  property var leftHist: []
  property var rightHist: []

  function open(payload) {
    nextDisk = !!(payload && payload.mode === "disk")
    opened = true

    if (test.running && nextDisk !== disk) {
      stop()
      queued = true
      return
    }

    start()
  }

  function start() {
    queued = test.running && !wanted
    if (test.running) return
    disk = nextDisk
    wanted = true
    readings = {}
    error = ""
    test.run()
  }

  function stop() {
    wanted = false
    queued = false
    test.running = false
  }

  function close() {
    opened = false
    stop()
  }

  function expandScale(value) {
    for (let i = 0; i < scaleStops.length; i++) {
      if (value <= scaleStops[i] * 0.92) {
        if (scaleStops[i] > fullScale) fullScale = scaleStops[i]
        return
      }
    }

    fullScale = scaleStops[scaleStops.length - 1]
  }

  onScaleStopsChanged: fullScale = scaleStops[0]
  onLeftValueChanged: { expandScale(leftValue); if (leftValue > 0) leftHist = Util.historyPush(leftHist, leftValue) }
  onRightValueChanged: { expandScale(rightValue); if (rightValue > 0) rightHist = Util.historyPush(rightHist, rightValue) }

  Behavior on fullScale {
    NumberAnimation { duration: Style.motion.slow; easing.type: Easing.BezierSpline; easing.bezierCurve: Style.motion.enter }
  }

  // the scripts print one JSON object per line; {error} carries a failure
  JsonProcess {
    id: test
    streaming: true
    command: [Paths.script(root.disk ? "disk-speedtest.nu" : "network-speedtest.nu")]
    onRunningChanged: if (running) { root.fullScale = root.scaleStops[0]; root.leftHist = []; root.rightHist = [] }
    onParsed: function (data) {
      root.readings = Object.assign({}, root.readings, data)
      if (data.error) root.error = data.error
    }
  }

  Connections {
    target: test.process

    function onExited(exitCode) {
      if (root.wanted && exitCode !== 0 && root.error === "") root.error = "exited with " + exitCode
      root.wanted = false
      if (root.queued) Qt.callLater(root.start)
    }
  }

  OverlayCard {
    id: overlay
    name: "speedtest"
    title: (root.disk ? root.readings.disk : root.readings.name) || (root.disk ? "disk speed" : "speed test")
    hints: test.running ? [["ESC", "close"]] : [["ENTER", "run again"], ["ESC", "close"]]
    cardWidth: inner.implicitWidth + chromeWidth
    cardHeight: inner.implicitHeight + chromeHeight
    open: root.opened
    onDismissed: root.close()

    onOpenChanged: {
      if (open) Qt.callLater(function() {
        if (!overlay.open) return
        keyCatcher.forceActiveFocus()
        leftGauge.ignite()
        rightGauge.ignite()
      })
    }

    Item {
      id: keyCatcher
      anchors.fill: parent
      focus: true

      Keys.onEscapePressed: root.close()
      Keys.onReturnPressed: if (!test.running) root.start()
      Keys.onEnterPressed: if (!test.running) root.start()
    }

    Column {
      id: inner
      spacing: Style.spacing.lg

      Row {
        spacing: Style.spacing.xl
        Gauge {
          id: leftGauge
          label: root.disk ? "READ" : "DOWNLOAD"
          value: root.leftValue
          live: test.running && !root.rightStarted
          history: root.leftHist
        }
        Gauge {
          id: rightGauge
          label: root.disk ? "WRITE" : "UPLOAD"
          value: root.rightValue
          live: test.running && root.rightStarted
          history: root.rightHist
        }
      }

      Label {
        width: inner.width
        visible: text !== ""
        text: !root.disk && root.readings.ping ? "> PING " + root.readings.ping + " ms" : ""
        color: Colors.menu.text
        font.letterSpacing: Style.labelTracking
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
      }

      Label {
        width: inner.width
        visible: root.error !== ""
        text: "! " + root.error
        color: Colors.urgentText
        caption: true
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
      }

      Item {
        width: inner.width
        implicitHeight: runAgain.implicitHeight
        height: implicitHeight
        Button {
          id: runAgain
          variant: "action"
          anchors.horizontalCenter: parent.horizontalCenter
          text: "run again"
          foreground: Colors.menu.text
          enabled: !test.running
          opacity: test.running ? 0 : 1
          onClicked: root.start()

          FadeBehavior on opacity {}
        }
      }
    }
  }

  component Gauge: Column {
    id: g

    required property string label
    required property real value
    required property bool live
    property var history: []
    readonly property real gaugeWidth: Style.space(260)

    readonly property bool engaged: live || value > 0

    property real shown: 0
    readonly property real reading: ignition.running ? value : shown
    readonly property real fullScale: root.fullScale
    readonly property real fraction: fullScale > 0 ? Math.max(0, Math.min(1, shown / fullScale)) : 0

    width: gaugeWidth
    spacing: Style.spacing.md
    opacity: engaged ? 1 : 0.5

    Behavior on opacity {
      NumberAnimation { duration: Style.motion.base; easing.type: Easing.BezierSpline; easing.bezierCurve: Style.motion.enter }
    }

    Behavior on shown {
      enabled: !ignition.running
      NumberAnimation { duration: Style.motion.ambient; easing.type: Style.motion.ambientEasing }
    }

    onValueChanged: {
      if (!ignition.running) shown = value
    }

    function ignite() {
      ignition.restart()
    }

    SequentialAnimation {
      id: ignition
      NumberAnimation { target: g; property: "shown"; to: g.fullScale; duration: Style.motion.ambient; easing.type: Style.motion.ambientEasing }
      NumberAnimation { target: g; property: "shown"; to: 0; duration: Style.motion.ambient; easing.type: Style.motion.ambientEasing }
      onFinished: g.shown = g.value
    }

    PanelSectionHeader {
      width: g.gaugeWidth
      fontSize: Style.font.subtitle
      text: g.label
    }

    Hero {
      value: g.reading < 10 ? g.reading.toFixed(1) : String(Math.round(g.reading))
      unit: root.unit
      live: true
    }

    BarGauge {
      width: g.gaugeWidth
      height: Style.space(14)
      segments: 32
      value: g.fraction
      color: Colors.accent
    }

    Sparkline {
      width: g.gaugeWidth
      height: Style.space(46)
      values: g.history
      minValue: 0
      maxValue: g.fullScale
      color: Colors.accent
    }
  }
}
