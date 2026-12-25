pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.Commons
import qs.Ui
import "../NotificationLogic.js" as NotificationLogic

BorderSurface {
  id: root

  property string app: ""
  property string appIcon: ""
  property string summary: ""
  property string body: ""
  property string image: ""
  property string glyph: ""
  property int urgency: NotificationLogic.URGENCY_NORMAL
  property double timestamp: 0

  property string variant: "toast"
  readonly property bool isRow: variant === "row"

  property int bodyLines: 3
  // the body is longer than bodyLines shows
  readonly property alias truncated: bodyText.truncated
  // wider than any card line: the elide tail's length
  readonly property int elideTailChars: 160

  property double now: 0

  property var actions: []
  // a long action label elides at this width, its whole text in the tooltip
  readonly property real actionWidthMax: Style.space(180)
  property int groupCount: 1
  property int segmentsLeft: 0
  readonly property int gaugeSegments: 4
  property real lifetimeMs: 0
  property real remainingMs: 0
  property bool ticking: false
  // drains continuously while motion is on; the quarter steps stay for the power saver
  readonly property bool gaugeSmooth: Style.motion.enabled && lifetimeMs > 0
  property real gaugeFraction: 0

  function gaugeSync() {
    gaugeDrain.stop()
    gaugeFraction = lifetimeMs > 0 ? Math.min(1, remainingMs / lifetimeMs) : 0
    console.assert(gaugeFraction >= 0, "gaugeSync: less than no time left", remainingMs)
    if (!ticking || !gaugeSmooth || isRow) return
    gaugeDrain.duration = remainingMs
    console.assert(gaugeDrain.duration >= 0, "gaugeSync: the gauge drains backwards", remainingMs)
    gaugeDrain.start()
  }

  onLifetimeMsChanged: gaugeSync()
  onRemainingMsChanged: gaugeSync()
  onTickingChanged: gaugeSync()
  onGaugeSmoothChanged: gaugeSync()
  Component.onCompleted: gaugeSync()

  NumberAnimation { id: gaugeDrain; target: root; property: "gaugeFraction"; to: 0; easing.type: Easing.Linear }

  function formatTime(ts, ref) {
    if (!ts) return ""
    console.assert(ts > 0, "formatTime: a time before the epoch", ts)
    var when = new Date(ts * (ts < 1e12 ? 1000 : 1))
    console.assert(!isNaN(when.getTime()), "formatTime: no time", ts)
    if (ref && Math.round((ref - when.getTime()) / 1000) < 60) return "NOW"
    var sameDay = when.toDateString() === (ref ? new Date(ref) : new Date()).toDateString()
    return Qt.formatDateTime(when, sameDay ? Util.timeFormat : Util.dayFormat + " " + Util.timeFormat)
  }

  readonly property bool hovered: hoverTracker.hovered
  readonly property string timeLabel: formatTime(timestamp, now)

  signal closeRequested()
  // a history row's app: muted, its later toasts go straight to history; M or the bell mark switches it
  property bool appMuted: false
  signal muteRequested()
  signal cardClicked()
  signal actionInvoked(string identifier)
  // a stored image swept from disk, a missing image-path file or icon fall back to the app icon
  property bool imageFailed: false
  onImageChanged: imageFailed = false
  readonly property string imageSource: {
    var target = NotificationLogic.iconProviderTarget(image)
    return target === "" ? image : Util.iconSource(target)
  }
  readonly property string smallIconSource: imageSource.length > 0 && !imageFailed ? imageSource : Util.iconSource(appIcon)
  readonly property bool hasGlyph: glyph.length > 0
  // a one-line toast tightens around its glyph or the summary's own; a history row keeps every row's icon slot and inset
  readonly property bool compactGlyph: !isRow && hasGlyph && smallIconSource.length === 0 && singleLineToast
  readonly property bool hasSmallIcon: smallIconSource.length > 0
  readonly property bool summaryStartsWithGlyph: NotificationLogic.summaryStartsWithGlyph(summary)
  readonly property bool singleLineToast: sanitizedBody.length === 0
  readonly property bool collapseRedundantIcon: !isRow && singleLineToast && !hasGlyph && summaryStartsWithGlyph
  readonly property string sanitizedBody: NotificationLogic.sanitizeBody(body, app, appIcon)
  readonly property string styledBody: NotificationLogic.styledBody(sanitizedBody)

  readonly property real edge: isRow ? 0 : Style.surface.borderWidth
  readonly property bool critical: urgency === NotificationLogic.URGENCY_CRITICAL
  // the panels' inset: a toast pads like a hover panel, a history row stays on the panel's own rhythm
  readonly property real padX: isRow ? Style.spacing.md : Style.surface.padding

  implicitWidth: root.isRow ? Style.panelWidth.normal : Style.space(420)
  implicitHeight: mainColumn.implicitHeight + edge * 2
  color: isRow && activeFocus ? Style.focusFill
    : isRow && hovered ? Style.hoverFill
    : "transparent"
  Behavior on color { ColorAnimation { duration: Style.motion.fast; easing.type: Style.motion.fastEasing } }
  clip: true

  HoverHandler { id: hoverTracker }

  // a history row is in the panel's focus chain: Return opens it as a click does, Delete removes it as a right click
  activeFocusOnTab: root.isRow
  Keys.onReturnPressed: if (root.isRow) root.cardClicked()
  Keys.onEnterPressed: if (root.isRow) root.cardClicked()
  Keys.onDeletePressed: if (root.isRow) root.closeRequested()
  Keys.onPressed: function(event) {
    if (!root.isRow || root.app === "" || event.text !== "m") return
    root.muteRequested()
    event.accepted = true
  }

  GlassCard {
    visible: !root.isRow
    anchors.fill: parent
    z: -1
  }

  // critical is an urgent mark on the left; a toast's sits inside its hairline, clear of the corner brackets
  Rectangle {
    visible: root.critical
    anchors.left: parent.left
    anchors.leftMargin: root.edge
    anchors.verticalCenter: parent.verticalCenter
    width: Style.space(2)
    height: parent.height - (root.isRow ? Style.space(8) : (root.edge + Style.fx.bracketLen + Style.spacing.xs) * 2)
    color: Colors.urgent
  }

  MouseArea {
    anchors.fill: parent
    cursorShape: Qt.PointingHandCursor
    acceptedButtons: Qt.LeftButton | Qt.RightButton
    onClicked: function(mouse) { mouse.button === Qt.RightButton ? root.closeRequested() : root.cardClicked() }
  }

  ColumnLayout {
    id: mainColumn
    anchors.top: parent.top
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.topMargin: root.edge
    anchors.leftMargin: root.edge
    anchors.rightMargin: root.edge
    spacing: 0

    RowLayout {
      Layout.fillWidth: true
      Layout.leftMargin: root.padX
      Layout.rightMargin: root.padX
      Layout.topMargin: root.isRow ? Style.spacing.sm : Style.spacing.md
      Layout.bottomMargin: root.isRow ? Style.spacing.sm : Style.spacing.md
      spacing: root.collapseRedundantIcon ? 0 : (root.compactGlyph ? Style.spacing.sm : Style.spacing.md)

      Item {
        id: smallIconSlot
        Layout.preferredWidth: visible ? (root.isRow ? Style.space(24) : Style.space(32)) : 0
        Layout.preferredHeight: visible ? (root.isRow ? Style.space(24) : Style.space(32)) : 0
        Layout.alignment: Qt.AlignTop
        visible: root.isRow || (!root.collapseRedundantIcon && !root.compactGlyph
          && (root.hasSmallIcon || root.hasGlyph) && (root.hasGlyph || smallIconImage.status !== Image.Error))

        Image {
          id: smallIconImage
          anchors.fill: parent
          source: root.smallIconSource
          sourceSize.width: smallIconSlot.width * Screen.devicePixelRatio
          sourceSize.height: smallIconSlot.height * Screen.devicePixelRatio
          fillMode: Image.PreserveAspectFit
          // a notification's own image (image://qsimage) is gone once the app closes it, so it loads at once
          asynchronous: root.smallIconSource.indexOf("image://qsimage/") !== 0
          visible: !root.hasGlyph || smallIconImage.status === Image.Ready
          onStatusChanged: if (status === Image.Error && root.image.length > 0) root.imageFailed = true
        }

        Label {
          anchors.centerIn: parent
          visible: root.hasGlyph && smallIconImage.status !== Image.Ready
          text: root.glyph
          color: Colors.notifications.text
          icon: true
          font.pixelSize: Style.font.displayLarge
          layer.enabled: !root.isRow && Style.fx.glow > 0
          layer.effect: Glow {}
        }
      }

      Label {
        Layout.alignment: Qt.AlignVCenter
        visible: root.compactGlyph
        text: root.glyph
        color: Colors.notifications.text
        icon: true
        font.pixelSize: Style.font.icon
      }

      ColumnLayout {
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignVCenter
        // a toast's text stops short of its close mark
        Layout.rightMargin: root.isRow ? Style.spacing.md : closeMark.width + Style.shape.chamfer - root.padX
        spacing: Style.spacing.xxs

        Row {
          Layout.fillWidth: true
          spacing: Style.spacing.xs
          visible: root.app.length > 0 || root.timeLabel.length > 0

          readonly property bool showDot: root.app.length > 0 && root.timeLabel.length > 0
          readonly property real dotSlotWidth: showDot ? dotText.implicitWidth + spacing : 0

          Caption {
            width: Math.min(implicitWidth, parent.width - timeText.implicitWidth - parent.dotSlotWidth - parent.spacing)
            text: root.app.toUpperCase() + (root.groupCount > 1 ? " x" + root.groupCount : "")
            elide: Text.ElideRight
          }

          Caption {
            id: dotText
            visible: parent.showDot
            text: "::"
          }

          Caption {
            id: timeText
            text: root.timeLabel
          }
        }

        Label {
          Layout.fillWidth: true
          visible: root.summary.length > 0
          text: NotificationLogic.joinHyphens(root.summary)
          color: Colors.notifications.text
          font.bold: true
          wrapMode: Text.WrapAtWordBoundaryOrAnywhere
          elide: Text.ElideRight
          maximumLineCount: 2
        }

        Label {
          id: bodyText
          Layout.fillWidth: true
          Layout.topMargin: Style.spacing.xxs
          visible: root.sanitizedBody.length > 0
          // Qt elides a cut at a line end only when what follows the last shown line is wider than a line: a cut
          // body gets a wide transparent tail past it, so every cut shows Qt's one ellipsis
          text: bodyFit.truncated
            ? root.styledBody + "<br/><font color=\"#00000000\">" + "M".repeat(root.elideTailChars) + "</font>"
            : root.styledBody
          textFormat: Text.StyledText
          color: Colors.notifications.text
          linkColor: Colors.accentText
          // same https-only allowlist as a notification's default action
          onLinkActivated: function (link) {
            var argv = NotificationLogic.parseExecArgv(JSON.stringify(["xdg-open", link]))
            if (argv) Quickshell.execDetached(["uwsm-app", "--"].concat(argv))
          }
          wrapMode: Text.WrapAtWordBoundaryOrAnywhere
          elide: Text.ElideRight
          maximumLineCount: Math.max(1, root.bodyLines)

          // the body laid out alone, without the tail: whether it is cut
          Text {
            id: bodyFit
            visible: false
            width: bodyText.width
            font: bodyText.font
            textFormat: bodyText.textFormat
            wrapMode: bodyText.wrapMode
            maximumLineCount: bodyText.maximumLineCount
            text: root.styledBody
          }
        }

        Flow {
          id: actionFlow
          Layout.fillWidth: true
          Layout.topMargin: Style.spacing.xs
          visible: !root.isRow && root.actions.length > 0
          spacing: Style.spacing.xs

          Repeater {
            model: root.isRow ? [] : root.actions

            Button {
              variant: "chip"
              required property var modelData
              readonly property real widthMax: Math.min(root.actionWidthMax, actionFlow.width)
              width: Math.min(implicitWidth, widthMax)
              text: modelData.text
              tooltipText: implicitWidth > widthMax ? modelData.text : ""
              upper: false
              onClicked: root.actionInvoked(modelData.id)
            }
          }
        }
      }
    }

    // one unbroken track; dashes this close to the bottom stroke read as gaps in the border
    Rectangle {
      id: gauge
      Layout.fillWidth: true
      Layout.leftMargin: root.padX
      Layout.rightMargin: root.padX
      Layout.bottomMargin: Style.spacing.md
      implicitHeight: Style.spacing.xxs
      visible: !root.isRow && root.segmentsLeft > 0
      color: Util.alpha(gaugeFill.color, Style.emphasis.disabled * 0.5)

      Rectangle {
        id: gaugeFill
        width: gauge.width * (root.gaugeSmooth ? root.gaugeFraction : Math.min(1, root.segmentsLeft / root.gaugeSegments))
        height: gauge.height
        color: root.critical ? Colors.urgent : Colors.accent
        opacity: Style.emphasis.dim
        Behavior on width {
          enabled: !root.gaugeSmooth
          NumberAnimation { duration: Style.motion.base; easing.type: Easing.BezierSpline; easing.bezierCurve: Style.motion.enter }
        }
      }
    }
  }

  // always on a toast, where a plain click runs the default action instead; on hover or focus in a history row
  Button {
    id: closeMark
    anchors.top: parent.top
    anchors.right: parent.right
    anchors.topMargin: root.edge + (root.isRow ? Style.spacing.xs : Style.spacing.sm)
    anchors.rightMargin: root.edge + Style.shape.chamfer
    variant: "icon"
    iconText: "\u{f00d}"
    // a history row shows it only on the hover or focus fill, where dim text is under 4.5:1
    foreground: hot || root.isRow ? Colors.notifications.text : Colors.textDim
    fontSize: Style.font.caption
    visible: opacity > 0
    opacity: root.hovered || root.activeFocus || !root.isRow ? 1 : 0
    onClicked: root.closeRequested()

    Behavior on opacity { NumberAnimation { duration: Style.motion.fast; easing.type: Style.motion.fastEasing } }
  }

  // a history row's mute, beside its close mark and shown with it; a muted app's stays, so it reads at a glance
  Button {
    anchors.top: closeMark.top
    anchors.right: closeMark.left
    anchors.rightMargin: Style.spacing.xs
    variant: "icon"
    iconText: root.appMuted ? "\u{f009b}" : "\u{f009a}"
    tooltipText: root.appMuted ? "Unmute app" : "Mute app"
    foreground: root.appMuted ? Colors.textDim : Colors.notifications.text
    fontSize: Style.font.caption
    visible: root.isRow && root.app !== "" && opacity > 0
    opacity: root.hovered || root.activeFocus || root.appMuted ? 1 : 0
    onClicked: root.muteRequested()

    Behavior on opacity { NumberAnimation { duration: Style.motion.fast; easing.type: Style.motion.fastEasing } }
  }

  component Caption: Label {
    dim: true
    highlighted: root.isRow && (root.hovered || root.activeFocus)
    caption: true
    font.letterSpacing: Style.labelTracking
  }
}
