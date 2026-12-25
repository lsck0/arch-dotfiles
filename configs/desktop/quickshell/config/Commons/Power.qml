pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower

Singleton {
  id: root

  readonly property string path: Paths.runtimeDir + "/toggles/powersaver"

  property bool saver: false

  // one logind watcher for every bar: PrepareForSleep, among the manager's few other signals
  signal logindSignaled()

  readonly property bool onBattery: UPower.onBattery === true
  onOnBatteryChanged: sync()
  Component.onCompleted: sync()

  function sync() {
    console.assert(root.path.startsWith(Paths.runtimeDir),
      "sync: the switch's state lies outside the runtime dir", root.path)
    console.assert(UPower.onBattery === root.onBattery, "sync: tells the switch an old power source", root.onBattery)
    Quickshell.execDetached([Paths.toggle("toggle-powermode.nu"), "sync"])
  }

  function reload() {
    console.assert(file.path === root.path, "reload: reads another file", file.path)
    console.assert(!file.printErrors, "reload: a missing state file would fill the journal")
    file.reload()
  }

  EventWatcher {
    command: ["gdbus", "monitor", "--system", "--dest", "org.freedesktop.login1", "--object-path", "/org/freedesktop/login1"]
    onFired: root.logindSignaled()
  }

  FileView {
    id: file
    path: root.path
    printErrors: false
    onLoaded: root.saver = String(text() || "").trim() === "on"
    onLoadFailed: root.saver = false
  }
}
