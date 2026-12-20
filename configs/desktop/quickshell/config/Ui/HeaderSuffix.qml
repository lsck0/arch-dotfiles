import QtQuick
import qs.Commons

// mixed case and dim after a header's uppercased text: a unit, a count or a state, which the casing would garble
Text {
  // the header label this sits after
  required property Text header

  visible: text !== ""
  x: header.leftPadding + header.contentWidth + Style.spacing.xs
  y: header.topPadding
  textFormat: Text.PlainText
  color: Colors.textDim
  font.family: header.font.family
  font.pixelSize: header.font.pixelSize
}
