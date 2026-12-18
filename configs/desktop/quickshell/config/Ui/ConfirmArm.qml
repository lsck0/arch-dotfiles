import QtQuick

// A destructive action's two steps: the first press arms it, Y/ENTER or a second click confirms, N/ESC keeps it and
// any other key disarms and passes on; key autorepeat and a lone modifier never arm, confirm or disarm. One arm serves
// several targets (a row's id, an action's index): a press on another target arms that one instead.
QtObject {
  id: root

  property bool armed: false
  property var target
  property double armedAtMs: 0
  // a click closer than this to the arming one is the same press held or double-clicked
  readonly property int clickDelayMs: 400
  readonly property var modifierKeys: [Qt.Key_Shift, Qt.Key_Control, Qt.Key_Alt, Qt.Key_Meta]

  signal confirmed(var target)

  function arm(target) {
    root.target = target
    root.armed = true
    root.armedAtMs = Date.now()
  }

  function disarm() {
    root.armed = false
    root.target = undefined
  }

  function press(byKey, target) {
    if (!root.armed || root.target !== target) {
      root.arm(target)
    } else if (byKey || Date.now() - root.armedAtMs >= root.clickDelayMs) {
      root.disarm()
      root.confirmed(target)
    }
  }

  function answer(event) {
    if (!root.armed || root.modifierKeys.includes(event.key)) return
    if (event.isAutoRepeat) event.accepted = true
    else if ([Qt.Key_Y, Qt.Key_Return, Qt.Key_Enter].includes(event.key)) { root.press(true, root.target); event.accepted = true }
    else if (event.key === Qt.Key_N || event.key === Qt.Key_Escape) { root.disarm(); event.accepted = true }
    else root.disarm()
  }
}
