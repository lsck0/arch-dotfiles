import QtQuick
import qs.Commons

// a braille spinner for a control whose action still runs; three still dots where motion is off
Label {
  id: root

  property bool running: true

  readonly property var frames: ["\u280b", "\u2819", "\u2839", "\u2838", "\u283c", "\u2834", "\u2826", "\u2827", "\u2807", "\u280f"]
  readonly property int frameMs: 80
  property int frame: 0

  text: Style.motion.enabled ? frames[frame] : "..."
  color: Colors.accentText
  caption: true

  Timer {
    interval: root.frameMs
    repeat: true
    running: root.running && root.visible && Style.motion.enabled
    onTriggered: root.frame = (root.frame + 1) % root.frames.length
  }
}
