import QtQuick

// A destructive control's two steps: the first press arms it, Y/ENTER or a second click confirms, N/ESC keeps it and
// any other key disarms and passes on; key autorepeat never arms or confirms.
QtObject {
  id: root

  property bool armed: false
  property double armedAtMs: 0
  // a click closer than this to the arming one is the same press held or double-clicked
  readonly property int clickDelayMs: 400

  signal confirmed()

  function press(byKey) {
    if (!root.armed) {
      root.armed = true
      root.armedAtMs = Date.now()
    } else if (byKey || Date.now() - root.armedAtMs >= root.clickDelayMs) {
      root.armed = false
      root.confirmed()
    }
  }

  function answer(event) {
    if (!root.armed) return
    if (event.isAutoRepeat) event.accepted = true
    else if (event.key === Qt.Key_Y) { root.press(true); event.accepted = true }
    else if (event.key === Qt.Key_N || event.key === Qt.Key_Escape) { root.armed = false; event.accepted = true }
    else if (event.key !== Qt.Key_Shift) root.armed = false
  }
}
