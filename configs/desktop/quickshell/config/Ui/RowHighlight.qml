import QtQuick
import qs.Commons

// a clickable row's hover and focus fill and its pointer, laid under the row's content
Item {
  id: root

  property Item owner
  property bool clickable: false
  property real rightMargin: -Style.spacing.xs
  readonly property bool hovered: area.containsMouse

  signal clicked()

  anchors.fill: parent

  Rectangle {
    anchors.fill: parent
    anchors.leftMargin: -Style.spacing.xs
    anchors.rightMargin: root.rightMargin
    visible: root.clickable
    radius: Style.shape.data
    color: root.owner && root.owner.activeFocus ? Style.focusFill : root.hovered ? Style.hoverFill : "transparent"
    Behavior on color { ColorAnimation { duration: Style.motion.fast; easing.type: Style.motion.fastEasing } }
  }

  MouseArea {
    id: area
    anchors.fill: parent
    enabled: root.clickable
    hoverEnabled: root.clickable
    cursorShape: Qt.PointingHandCursor
    onClicked: root.clicked()
  }
}
