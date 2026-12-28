import QtQuick
import qs.Commons

// a panel's row: an action, a toggle, or an entry of a live list with its own controls at the end
Rectangle {
  id: root

  // over the row's mouse area at its end, so a control's click is its own
  default property alias controls: controlRow.data
  property string label: ""
  property string glyph: ""
  property string trailing: ""
  // the row's action still runs: a spinner stands in the trailing text's place
  property bool busy: false

  property bool stateMarker: false
  // labels read like the stat rows beside them; a name (a player, a module) opts out
  property bool upper: true

  property bool on: false
  // the trailing text names a failure
  property bool failed: false
  // a control over the row is under the pointer: the row stays lit beneath it
  property bool controlHovered: false
  readonly property bool hovered: (mouse.containsMouse && enabled) || controlHovered

  property bool filled: false
  property bool centered: false

  // destructive: activated fires only once a press armed it and Y/ENTER or a second click confirmed (ConfirmArm)
  property bool confirm: false
  readonly property bool armed: arm.armed
  // a confirm waiting for its answer, its own (armed) or a caller's: the trailing text asks it
  property bool confirming: armed

  signal activated()
  signal secondaryActivated()

  function press(event) {
    console.assert(!event || event.key !== undefined, "press: no key event", root.label)
    console.assert(root.enabled, "press: a disabled row was pressed", root.label)
    if (!root.confirm) root.activated()
    else if (!event || !event.isAutoRepeat) arm.press(event !== null)
  }

  ConfirmArm { id: arm; onConfirmed: root.activated() }
  onConfirmChanged: arm.disarm()
  onActiveFocusChanged: if (!activeFocus) arm.disarm()

  activeFocusOnTab: enabled
  Keys.onReturnPressed: function(event) { root.press(event) }
  Keys.onEnterPressed: function(event) { root.press(event) }
  Keys.onSpacePressed: function(event) { root.press(event) }
  Keys.onPressed: function(event) { arm.answer(event) }

  height: Style.row.list
  opacity: enabled ? 1 : Style.emphasis.disabled

  readonly property color _text: on ? Colors.menu.selectedText : Colors.menu.text
  readonly property bool highlighted: on || activeFocus || hovered

  color: mouse.pressed && enabled ? Style.pressedFill
    : on ? Colors.menu.selectedBackground
    : activeFocus ? Style.focusFill
    : hovered ? Style.hoverFill
    : filled ? Style.normalFill
    : "transparent"

  Behavior on color { ColorAnimation { duration: Style.motion.fast; easing.type: Style.motion.fastEasing } }

  SelectedMark { visible: root.on }

  Row {
    id: content
    anchors.left: root.centered ? undefined : parent.left
    anchors.leftMargin: root.centered ? 0 : Style.spacing.sm
    anchors.horizontalCenter: root.centered ? parent.horizontalCenter : undefined
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.spacing.xs

    Label {
      id: glyphText
      anchors.verticalCenter: parent.verticalCenter
      visible: root.glyph !== ""
      text: root.glyph
      color: root._text
      icon: true
      font.pixelSize: Style.font.icon

      layer.enabled: Style.fx.glow > 0 && root.on
      layer.effect: Glow {}
    }

    Label {
      id: markerText
      anchors.verticalCenter: parent.verticalCenter
      visible: root.glyph === "" && root.stateMarker
      text: root.on ? "*" : "o"
      color: root._text

      layer.enabled: Style.fx.glow > 0 && root.on
      layer.effect: Glow {}
    }

    Label {
      anchors.verticalCenter: parent.verticalCenter
      width: Math.max(0, Math.min(implicitWidth, root.width - Style.spacing.sm * 2
        - (glyphText.visible ? glyphText.implicitWidth + content.spacing : 0)
        - (markerText.visible ? markerText.implicitWidth + content.spacing : 0)
        - (trailingText.visible ? trailingText.implicitWidth + Style.spacing.xs : 0)
        - (busyMark.visible ? busyMark.implicitWidth + Style.spacing.xs : 0)
        - (controlRow.width > 0 ? controlRow.width + Style.spacing.xs : 0)))
      text: root.label
      color: root._text
      font.capitalization: root.upper ? Font.AllUppercase : Font.MixedCase
      font.letterSpacing: root.upper ? Style.labelTracking : 0
      elide: Text.ElideRight
    }
  }

  BusyMark {
    id: busyMark
    visible: root.busy
    anchors.right: controlRow.left
    anchors.rightMargin: Style.spacing.sm
    anchors.verticalCenter: parent.verticalCenter
  }

  Label {
    id: trailingText
    visible: root.trailing !== "" && !root.busy
    anchors.right: controlRow.left
    anchors.rightMargin: Style.spacing.sm
    anchors.verticalCenter: parent.verticalCenter
    text: root.confirming ? "> " + root.trailing.toUpperCase() + "?" : root.trailing
    color: root.confirming ? Colors.warnText : root.failed ? Colors.urgentText : root.highlighted ? Colors.foreground : Colors.textDim
    caption: true
  }

  MouseArea {
    id: mouse
    anchors.fill: parent
    enabled: root.enabled
    hoverEnabled: true
    acceptedButtons: Qt.LeftButton | Qt.RightButton
    cursorShape: Qt.PointingHandCursor
    onClicked: function(click) {
      if (click.button === Qt.RightButton) {
        root.secondaryActivated()
        return
      }
      if (root.confirm) root.forceActiveFocus()
      root.press(null)
    }
  }

  Row {
    id: controlRow
    anchors.right: parent.right
    anchors.rightMargin: width > 0 ? Style.spacing.xs : 0
    anchors.verticalCenter: parent.verticalCenter
  }

  Label {
    visible: root.activeFocus || root.hovered
    anchors.right: parent.left
    anchors.verticalCenter: parent.verticalCenter
    text: ">"
    color: root.activeFocus ? Colors.accentText : Util.alpha(Colors.accentText, Style.emphasis.faint)
    caption: true
  }
}
