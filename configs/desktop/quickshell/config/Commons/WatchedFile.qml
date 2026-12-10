import QtQuick
import Quickshell.Io

// A FileView that follows its file: it reloads on every change and re-arms the watch after each load.
FileView {
  id: root

  // a burst of writes within this is one reload; 0 reloads on every change
  property int settleMs: 0

  watchChanges: true
  printErrors: false
  onFileChanged: if (settleMs > 0) settle.restart(); else reload()
  onLoaded: Util.rearmWatch(this)

  property Timer settle: Timer {
    interval: root.settleMs
    onTriggered: root.reload()
  }
}
