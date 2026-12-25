import QtQuick

// the keyboard cursor of an overlay list: steps and pages clamp at the ends
QtObject {
  required property ListView list
  property real rowHeight: 0
  readonly property int pageRows: rowHeight > 0 ? Math.max(1, Math.floor((list.height + list.spacing) / (rowHeight + list.spacing))) : 1

  function clamp(index) {
    console.assert(Number.isInteger(index), "clamp: no row", index)
    const at = Math.max(0, Math.min(index, list.count - 1))
    console.assert(list.count === 0 || at < list.count, "clamp: a row past the end", at, list.count)
    return at
  }

  function step(from, delta) {
    console.assert(Number.isInteger(delta), "step: no number of rows", delta)
    return clamp(from + delta)
  }

  function page(from, delta) {
    console.assert(Math.abs(delta) === 1, "page: goes one page up or down, not", delta)
    console.assert(pageRows >= 1, "page: a page without a row", pageRows)
    console.assert(rowHeight >= 0, "page: a row less than nothing high", rowHeight)
    return clamp(from + delta * pageRows)
  }
}
