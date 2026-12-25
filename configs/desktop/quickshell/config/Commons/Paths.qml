pragma Singleton
import QtQuick
import Quickshell

QtObject {
  readonly property string home: Quickshell.env("HOME")

  readonly property string shellDir: Quickshell.shellDir

  readonly property string dotfiles: envDir("DOTFILES", home + "/projects/arch-dotfiles")
  readonly property string config: envDir("XDG_CONFIG_HOME", home + "/.config")
  readonly property string state: envDir("XDG_STATE_HOME", home + "/.local/state") + "/quickshell"
  readonly property string cache: envDir("XDG_CACHE_HOME", home + "/.cache") + "/quickshell"
  readonly property string wal: envDir("XDG_CACHE_HOME", home + "/.cache") + "/wal"
  // the bare runtime dir holds files shared with the nu helpers (quickshell-pomodoro, toggles/, ...)
  readonly property string runtimeDir: envDir("XDG_RUNTIME_DIR", "/tmp")
  readonly property string runtime: runtimeDir + "/quickshell"

  readonly property string notes: home + "/sync/notes/notes.md"
  // capture.nu's # notes, shown read-only beside notes.md
  readonly property string inbox: home + "/sync/notes/inbox.md"

  readonly property string wallpaperList: dotfiles + "/configs/core/wallust/scripts/wallpaper-list.nu"
  readonly property string themes: dotfiles + "/themes"

  function envDir(name, fallback) {
    console.assert(/^[A-Z][A-Z_]*$/.test(name), "envDir: no variable's name", name)
    console.assert(fallback.startsWith("/"), "envDir: the fallback is relative", name, fallback)
    return (String(Quickshell.env(name) || "").trim() || fallback).replace(/\/+$/, "")
  }

  // a path under home as ~/..., the way a label shows it
  function tilde(path) {
    console.assert(home.startsWith("/"), "tilde: HOME is relative", home)
    const label = path === home || path.indexOf(home + "/") === 0 ? "~" + path.slice(home.length) : path
    console.assert(!label.startsWith(home + "/"), "tilde: home stays spelled out", label)
    return label
  }

  function toggle(name) {
    console.assert(/^[a-z-]+\.nu$/.test(name), "toggle: no toggle script's name", name)
    const path = dotfiles + "/scripts/toggles/" + name
    console.assert(path.startsWith("/"), "toggle: the checkout's path is relative", path)
    return path
  }

  function plugin(name) {
    console.assert(name.length > 0, "plugin: no plugin's name")
    console.assert(!name.startsWith("/"), "plugin: takes a path inside plugins/, not", name)
    return shellDir + "/plugins/" + name
  }

  function barWidget(name) {
    console.assert(!name.includes("/"), "barWidget: a widget's file, not a path", name)
    console.assert(name.includes("."), "barWidget: a widget's file without its extension", name)
    return plugin("bar/widgets/" + name)
  }

  function script(name) {
    console.assert(!name.startsWith("/"), "script: takes a file inside scripts/, not", name)
    console.assert(name.includes("."), "script: a script without its extension", name)
    return shellDir + "/scripts/" + name
  }

  function bin(name) {
    console.assert(name.length > 0, "bin: no command's name")
    console.assert(!name.includes("/"), "bin: a command, not a path", name)
    return home + "/.local/bin/" + name
  }

  function ipcCall(target, method) {
    console.assert(String(target).length > 0, "ipcCall: no target", method)
    console.assert(String(method).length > 0, "ipcCall: no method for", target)
    var argv = ["quickshell", "ipc", "-p", shellDir, "call", String(target), String(method)]

    for (let i = 2; i < arguments.length; i++) {
      let arg = arguments[i]
      if (arg !== undefined && arg !== null) argv.push(String(arg))
    }

    console.assert(argv.length <= 5 + arguments.length, "ipcCall: more words than were given", argv)
    return argv
  }
}
