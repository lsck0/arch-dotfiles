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

  function sync() { Quickshell.execDetached([Paths.toggle("toggle-powermode.nu"), "sync"]) }

  function reload() { file.reload() }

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
