pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons

// a bar widget's face: its glyph, then the readout children given to it
Row {
  id: root

  property string glyph: ""
  property color glyphColor: Colors.bar.text
  property bool glyphGlow: false
  property color glowColor: Style.fx.glowColor

  anchors.centerIn: parent
  spacing: Style.spacing.xs

  Label {
    anchors.verticalCenter: parent.verticalCenter
    text: root.glyph
    color: root.glyphColor
    icon: true
    font.pixelSize: Style.font.icon
    layer.enabled: Style.fx.glow > 0 && root.glyphGlow
    layer.effect: Glow { shadowColor: root.glowColor }
  }
}
