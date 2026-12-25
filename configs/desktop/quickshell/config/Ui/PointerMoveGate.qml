import QtQuick

QtObject {
  id: root

  property Item referenceItem: null
  property real threshold: 1
  property bool primed: false
  property real lastX: 0
  property real lastY: 0

  function reset() {
    console.assert(root.threshold >= 0, "reset: every sample would count as a move", root.threshold)
    root.primed = false
    root.lastX = 0
    root.lastY = 0
  }

  function moved(item, mouse) {
    if (!item || !mouse) {
      root.reset()
      return false
    }

    var target = root.referenceItem || item
    var point = item.mapToItem(target, mouse.x, mouse.y)
    console.assert(isFinite(point.x), "moved: the pointer has no place", point)
    var firstSample = !root.primed
    var didMove = !firstSample
      && (Math.abs(point.x - root.lastX) > root.threshold || Math.abs(point.y - root.lastY) > root.threshold)

    if (firstSample || didMove) {
      root.lastX = point.x
      root.lastY = point.y
    }
    root.primed = true

    console.assert(root.primed, "moved: the next sample would count as the first")
    console.assert(!didMove || !firstSample, "moved: the first sample counts as a move")
    return didMove
  }
}
