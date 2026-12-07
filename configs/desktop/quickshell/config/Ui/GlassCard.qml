pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons

// the one card material; children lie between the fill and the corner brackets
Item {
  id: root

  default property alias content: holder.data
  readonly property alias shape: shape
  property alias docked: shape.docked
  property alias strokeColor: shape.strokeColor
  property real bracketInset: 0
  property color bracketColor: Colors.accent
  property bool scanlines: true
  property bool flicker: false

  DockShape {
    id: shape
    anchors.fill: parent
  }

  // the scanlines are the glass's own texture: under the content, so no text is ever striped
  Item {
    x: shape.sideInset
    width: parent.width - shape.sideInset * 2
    height: parent.height
    Scanlines { shown: root.scanlines; flicker: root.flicker }
  }

  Item {
    id: holder
    anchors.fill: parent
  }

  Item {
    x: shape.sideInset
    width: parent.width - shape.sideInset * 2
    height: parent.height
    // brackets mark free corners: a docked card's top ones run into the bar
    HudFrame { color: root.bracketColor; inset: root.bracketInset; chamfer: shape.cut; chamferCorner: shape.cutCorner; topArms: !shape.docked }
  }
}
