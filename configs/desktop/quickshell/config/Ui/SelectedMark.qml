import QtQuick
import qs.Commons

// the selection bar along a row's or chip's left edge
Rectangle {
  property color foreground: Colors.menu.text
  property color accent: Colors.accent

  width: Style.selectedBorderWidth
  height: parent ? parent.height : 0
  color: Style.selectedMarkColor(foreground, accent)
}
