import QtQuick
import qs.Commons

// highlighted: dim text is under 4.5:1 on selected or hovered fills, so it reads as normal text there
Text {
  property bool caption: false
  property bool icon: false
  property bool dim: false
  property bool highlighted: false

  textFormat: Text.PlainText
  color: dim && !highlighted ? Colors.textDim : Colors.foreground
  font.family: icon ? Style.font.iconFamily : Style.font.family
  font.pixelSize: caption ? Style.font.caption : Style.font.body
}
