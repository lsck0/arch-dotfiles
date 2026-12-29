import QtQuick
import qs.Commons

Rectangle {
  property color accent: Colors.accent

  anchors.fill: parent
  color: "transparent"
  border.width: Style.normalBorderWidth
  border.color: accent
}
