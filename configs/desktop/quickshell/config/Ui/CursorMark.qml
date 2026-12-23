import QtQuick
import qs.Commons

// the ">" before the list row under the keyboard cursor; its width stays held on the other rows
Label {
  property bool shown: false

  width: Style.space(12)
  text: shown ? ">" : ""
  color: Colors.accentText
  layer.enabled: shown && Style.fx.glow > 0
  layer.effect: Glow {}
}
