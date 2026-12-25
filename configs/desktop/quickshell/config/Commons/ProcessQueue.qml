import QtQuick

// Serial queue over the caller's Process: it runs runItem's item and calls done() from onExited.
QtObject {
  id: root

  property var items: []
  property bool running: false

  signal runItem(var item)

  function enqueue(item) {
    console.assert(item !== undefined, "enqueue: nothing to queue")
    root.items = root.items.concat([item])
    root.runNext()
    console.assert(root.running || root.items.length === 0, "enqueue: idle with items waiting", root.items.length)
  }

  function runNext() {
    if (root.running || root.items.length === 0) return
    var next = root.items[0]
    root.items = root.items.slice(1)
    console.assert(next !== undefined, "runNext: an empty place in the queue")
    console.assert(!root.running, "runNext: a change handler of items started a run of its own")
    root.running = true
    root.runItem(next)
  }

  function done() {
    console.assert(root.running, "done: done without a run")
    root.running = false
    root.runNext()
    console.assert(root.running || root.items.length === 0, "done: idle with items waiting", root.items.length)
  }
}
