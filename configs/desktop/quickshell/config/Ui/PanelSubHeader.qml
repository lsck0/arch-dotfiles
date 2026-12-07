import QtQuick
import qs.Commons

// a heading inside a section: no prefix, no glow, and no stop for the panel's Tab jump
Label {
  id: root

  // mixed case and dim after the uppercased text: a unit or a window, which the casing would garble
  property string suffix: ""

  rightPadding: suffix !== "" ? suffixText.implicitWidth + Style.spacing.xs : 0
  color: Colors.accentText
  caption: true
  font.capitalization: Font.AllUppercase
  font.letterSpacing: Style.headerTracking

  Text {
    id: suffixText
    visible: root.suffix !== ""
    x: root.leftPadding + root.contentWidth + Style.spacing.xs
    y: root.topPadding
    textFormat: Text.PlainText
    text: root.suffix
    color: Colors.textDim
    font.family: root.font.family
    font.pixelSize: root.font.pixelSize
  }
}
