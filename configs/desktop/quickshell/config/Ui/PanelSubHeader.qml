import QtQuick
import qs.Commons

// a heading inside a section: no prefix, no glow, and no stop for the panel's Tab jump
Label {
  id: root

  property string suffix: ""
  // headers render uppercase; one naming a thing (a device) opts out and keeps its casing
  property bool upper: true

  rightPadding: suffix !== "" ? suffixText.implicitWidth + Style.spacing.xs : 0
  color: Colors.accentText
  caption: true
  font.capitalization: upper ? Font.AllUppercase : Font.MixedCase
  font.letterSpacing: upper ? Style.headerTracking : 0

  HeaderSuffix { id: suffixText; header: root; text: root.suffix }
}
