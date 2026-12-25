import QtQuick
import qs.Commons

// The one input line: an accent `>`, the text or its dim placeholder, a block caret, an accent rule under it.
// The caller keeps its own input item; this only draws what it holds.
Item {
  id: root

  property string text: ""
  property string placeholder: ""
  property bool running: false
  // the rule's color, and the glyph's: Colors.urgent and urgentText mark a refused entry
  property color accent: Colors.accent
  property color glyphColor: Colors.accentText
  property color textColor: Colors.menu.text
  property color placeholderColor: Colors.textDim
  property real size: Style.font.heading

  implicitHeight: size + Style.spacing.controlPaddingY * 2

  Row {
    id: row
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.spacing.sm

    Label {
      id: glyph
      text: ">"
      color: root.glyphColor
      font.pixelSize: root.size
      font.bold: true
    }

    // a row of its own without spacing: the caret sits where the next character goes
    Row {
      Label {
        width: Math.min(implicitWidth, row.width - glyph.width - caret.width - row.spacing)
        text: root.text || root.placeholder
        color: root.text ? root.textColor : root.placeholderColor
        font.pixelSize: root.size
        elide: root.text ? Text.ElideLeft : Text.ElideRight
      }

      BlinkCaret { id: caret; size: root.size; prompt: true; running: root.running }
    }
  }

  Rectangle {
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    height: Style.spacing.xxs
    color: Util.alpha(root.accent, Style.surface.ruleAlpha)
  }
}
