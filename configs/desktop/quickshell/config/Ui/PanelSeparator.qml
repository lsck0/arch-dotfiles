import QtQuick
import qs.Commons

Rectangle {
  id: root

  property color foreground: Colors.foreground
  property real strength: Style.surface.dividerAlpha

  width: parent ? parent.width : implicitWidth
  implicitWidth: 100
  implicitHeight: 1
  height: 1
  color: Util.alpha(foreground, strength)
}
