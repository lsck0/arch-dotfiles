import QtQuick
import qs.Commons

// the bar's on mark, the focused workspace's and an active glyph's: the selected fill under an accent underline
Item {
  id: root

  property var bar: null

  Rectangle {
    y: Style.bar.pillInset
    width: parent.width
    height: parent.height - Style.bar.pillInset * 2
    color: Style.selectedFill
  }

  Rectangle {
    x: Style.bar.pillInset
    anchors.bottom: parent.bottom
    anchors.bottomMargin: Style.bar.pillInset
    width: Math.max(0, parent.width - Style.bar.pillInset * 2)
    height: Math.max(1, Style.space(2))
    color: Colors.accent
    layer.enabled: Style.fx.glow > 0 && !(root.bar && root.bar.quiet)
    layer.effect: Glow {}
  }
}
