import QtQuick
import qs.Commons

// the selection bar on a row's or chip's left edge: a pill set inside the rounded corner, not a line along it
Rectangle {
  property color foreground: Colors.menu.text
  property color accent: Colors.accent

  x: Style.spacing.xxs
  y: Style.spacing.sm
  width: Style.selectedBorderWidth
  height: Math.max(width, (parent ? parent.height : 0) - y * 2)
  radius: width / 2
  color: Style.selectedMarkColor(foreground, accent)
}
