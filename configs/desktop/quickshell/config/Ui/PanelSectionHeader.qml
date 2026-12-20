import QtQuick
import qs.Commons

Label {
  id: root

  readonly property bool panelSectionHeader: true

  property color foreground: Colors.accentText
  property string fontFamily: Style.font.family
  property real fontSize: Style.font.caption
  property string suffix: ""

  color: Colors.textFor(foreground)
  font.family: fontFamily
  font.pixelSize: fontSize
  font.bold: true

  font.capitalization: Font.AllUppercase
  font.letterSpacing: Style.headerTracking

  topPadding: Math.ceil(fontSize * 0.15)
  leftPadding: prefix.implicitWidth
  rightPadding: suffix !== "" ? suffixText.implicitWidth + Style.spacing.xs : 0

  Text {
    id: prefix
    y: root.topPadding
    textFormat: Text.PlainText
    text: "> "
    color: root.color
    font: root.font
    style: root.style
    styleColor: root.styleColor
  }

  HeaderSuffix { id: suffixText; header: root; text: root.suffix }

  // the glow as an outline, as Hero's live number and the OSD do: a blur layer per header costs a texture each
  style: Style.fx.glow > 0 ? Text.Outline : Text.Normal
  styleColor: Util.alpha(Style.fx.glowColor, Style.fx.glowOutlineAlpha)
}
