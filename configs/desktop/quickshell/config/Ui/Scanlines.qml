pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import qs.Commons

Item {
  id: root
  anchors.fill: parent
  visible: shown && (Style.fx.scanlineOpacity > 0 || Style.fx.flicker > 0)
  z: 10

  property bool shown: true
  property int spacing: Style.fx.scanlineSpacing
  property real strength: Style.fx.scanlineOpacity
  property bool flicker: false
  readonly property int flickerCycles: 2

  readonly property bool onScreen: visible && (QsWindow?.window ? !!QsWindow.window.visible : true) // qmllint disable missing-property

  // one line atop a spacing-high tile, repeated by the texture: every card shares the one cached image, and a
  // palette change only swaps its url
  readonly property color lineColor: Colors.background
  readonly property string tile: "data:image/svg+xml;utf8," + encodeURIComponent(
    "<svg xmlns='http://www.w3.org/2000/svg' width='1' height='" + Math.max(1, spacing) + "'>"
    + "<rect width='1' height='1' fill='rgb(" + [lineColor.r, lineColor.g, lineColor.b].map(c => Math.round(c * 255)).join(",")
    + ")' fill-opacity='" + Math.max(0, Math.min(1, strength)) + "'/></svg>")

  Image {
    anchors.fill: parent
    visible: root.onScreen && root.strength > 0
    source: visible ? root.tile : ""
    fillMode: Image.Tile
    horizontalAlignment: Image.AlignLeft
    verticalAlignment: Image.AlignTop
    smooth: false
  }

  Rectangle {
    anchors.fill: parent
    color: Colors.accent
    opacity: 0
    visible: root.flicker && Style.fx.flicker > 0
    SequentialAnimation on opacity {
      running: root.flicker && Style.fx.flicker > 0 && root.onScreen && Style.motion.enabled
      loops: root.flickerCycles
      NumberAnimation { to: Style.fx.flicker; duration: Style.motion.fast }
      NumberAnimation { to: 0; duration: Style.motion.base }
    }
  }
}
