import QtQuick
import qs.Commons

Rectangle {
  id: root

  property string label: ""
  property string glyph: ""
  property string trailing: ""

  property bool stateMarker: false
  // labels read like the stat rows beside them; a name (a player, a module) opts out
  property bool upper: true

  property bool on: false

  property bool filled: false
  property bool centered: false

  // destructive: activated fires only once a press armed it and Y/ENTER or a second click confirmed (ConfirmArm)
  property bool confirm: false
  readonly property bool armed: arm.armed

  signal activated()

  function press(event) {
    if (!root.confirm) root.activated()
    else if (!event || !event.isAutoRepeat) arm.press(event !== null)
  }

  ConfirmArm { id: arm; onConfirmed: root.activated() }
  onConfirmChanged: arm.armed = false
  onActiveFocusChanged: if (!activeFocus) arm.armed = false

  activeFocusOnTab: enabled
  Keys.onReturnPressed: function(event) { root.press(event) }
  Keys.onEnterPressed: function(event) { root.press(event) }
  Keys.onSpacePressed: function(event) { root.press(event) }
  Keys.onPressed: function(event) { arm.answer(event) }

  height: Style.row.list
  opacity: enabled ? 1 : Style.emphasis.disabled

  readonly property color _text: on ? Colors.menu.selectedText : Colors.menu.text
  readonly property bool highlighted: on || activeFocus || (mouse.containsMouse && enabled)

  color: mouse.pressed && enabled ? Style.pressedFill
    : on ? Colors.menu.selectedBackground
    : activeFocus ? Style.focusFill
    : mouse.containsMouse && enabled ? Style.hoverFill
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
        - (trailingText.visible ? trailingText.implicitWidth + Style.spacing.xs : 0)))
      text: root.label
      color: root._text
      font.capitalization: root.upper ? Font.AllUppercase : Font.MixedCase
      font.letterSpacing: root.upper ? Style.labelTracking : 0
      elide: Text.ElideRight
    }
  }

  Label {
    id: trailingText
    visible: root.trailing !== ""
    anchors.right: parent.right
    anchors.rightMargin: Style.spacing.sm
    anchors.verticalCenter: parent.verticalCenter
    text: root.armed ? "> " + root.trailing.toUpperCase() + "?" : root.trailing
    color: root.armed ? Colors.warnText : root.highlighted ? Colors.foreground : Colors.textDim
    caption: true
  }

  MouseArea {
    id: mouse
    anchors.fill: parent
    enabled: root.enabled
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: {
      if (root.confirm) root.forceActiveFocus()
      root.press(null)
    }
  }

  Label {
    visible: root.activeFocus || (mouse.containsMouse && root.enabled)
    opacity: root.activeFocus ? 1 : Style.emphasis.faint
    anchors.right: parent.left
    anchors.verticalCenter: parent.verticalCenter
    text: ">"
    color: Colors.accentText
    caption: true
  }
}
