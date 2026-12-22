import QtQuick
import qs.Commons

WidgetButton {
  id: root

  readonly property real slotSize: Style.bar.iconSlot
  readonly property real opticalSize: Style.bar.iconCanvas

  fontFamily: Style.font.iconFamily

  labelVisible: false
  hasVisualContent: text !== ""
  fontSize: Style.bar.iconFont
  fixedWidth: slotSize

  // an on state wears the focused workspace's mark; an indicator's glyph shows only while on, so it needs none
  BarPill {
    visible: root.active && root.useActiveColor
    anchors.fill: parent
    z: -1
    bar: root.bar
  }

  Item {
    anchors.centerIn: parent
    width: root.opticalSize
    height: root.opticalSize

    OpticalGlyph {
      anchors.fill: parent
      text: root.text
      fontFamily: root.fontFamily
      fontSize: root.fontSize
      color: root.active && root.useActiveColor ? root.activeColor : root.foreground

      layer.enabled: Style.fx.glow > 0 && root.active
      layer.effect: Glow {}
    }
  }
}
