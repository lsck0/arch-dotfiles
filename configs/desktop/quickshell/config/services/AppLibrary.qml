import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import "AppSearch.js" as AppSearch

Item {
  id: root

  property var configuredHiddenEntryIds: ({})
  property var desktopHiddenEntryIds: ({})

  property var iconIndex: ({})
  property var pendingIconIndex: ({})

  property int launchSerial: 0
  property int launchToplevelCount: 0
  property var launchActiveToplevel: null
  property var lastActiveToplevel: null
  property bool launchOsdOpen: false
  property string launchName: ""
  readonly property int launchNoticeMs: 3000

  signal appsChanged()

  // AppSearch.entryKeys per entry id, filled while typing; dropped before appsChanged tells the launcher
  property var searchIndex: ({})

  function isHiddenEntry(entry) {
    console.assert(!!entry, "isHiddenEntry: no entry")
    console.assert(typeof entry !== "string", "isHiddenEntry: takes the entry, not its id", entry)
    var id = String((entry && entry.id) || "")
    return root.configuredHiddenEntryIds[id] === true || root.desktopHiddenEntryIds[id] === true
  }

  function sortedEntries(query) {
    console.assert(typeof query === "string", "sortedEntries: takes a query, not", query)
    console.assert(Util.isPlainObject(root.searchIndex), "sortedEntries: the index is no map", root.searchIndex)
    var values = DesktopEntries.applications.values || []
    var now = Date.now()
    return AppSearch.sortedEntries(values, query,
      function(entry) { return root.isHiddenEntry(entry) },
      function(entry) { return AppSearch.frecencyRank(root.frecency[String(entry.id || "")], now) }, root.searchIndex)
  }

  property var frecency: ({})

  function recordLaunch(id) {
    console.assert(!!id, "recordLaunch: no entry")
    console.assert(Util.isPlainObject(root.frecency), "recordLaunch: the launches are no map", root.frecency)
    root.frecency = AppSearch.frecencyBump(root.frecency, String(id), Date.now())
    frecencyFile.setText(JSON.stringify(root.frecency) + "\n")
  }

  FileView {
    id: frecencyFile
    path: Paths.state + "/launcher-frecency.json"
    atomicWrites: true
    printErrors: false
    onLoaded: root.frecency = Util.parseObject(text())
    onLoadFailed: root.frecency = ({})
  }

  function iconSource(icon) {
    console.assert(typeof icon !== "object" || icon === null, "iconSource: takes an icon's name, not", icon)
    console.assert(Util.isPlainObject(root.iconIndex), "iconSource: the index is no map", root.iconIndex)
    var found = root.iconIndex[String(icon || "")]
    if (found && found.indexOf("/devices/") < 0) return Util.fileUrl(found)
    return Util.iconSource(icon) || (found ? Util.fileUrl(found) : "") || Quickshell.iconPath("application-x-executable", true)
  }

  function launch(desktopId, name) {
    console.assert(name !== undefined, "launch: no name to show", desktopId)
    var id = String(desktopId || "")
    if (!id) return

    root.recordLaunch(id)
    root.beginLaunchFeedback(name)
    console.assert(root.launchSerial > 0, "launch: a launch without its number", id)

    // the app keeps the launcher's stdout: this Process's pipe closes once gtk-launch returns, and EPIPE kills the app
    var argv = ["systemd-cat", "--identifier=" + id, "uwsm-app", "--", "gtk-launch", id + ".desktop"]

    // gtk-launch returns once the app is spawned; a second launch inside that moment goes without the exit check
    if (launchProc.running) {
      Quickshell.execDetached(argv)
      return
    }

    launchProc.serial = root.launchSerial
    launchProc.command = argv
    launchProc.running = true
  }

  function parseIdSet(rawText) {
    console.assert(typeof rawText !== "object" || rawText === null, "parseIdSet: takes lines of ids, not", rawText)
    var next = ({})
    for (const line of String(rawText || "").split("\n")) {
      const id = line.trim().replace(/\.desktop$/, "")
      if (id.length > 0) next[id] = true
    }
    console.assert(next[""] === undefined, "parseIdSet: an empty line hides every entry without an id")
    return next
  }

  function iconIndexScanCommand() {
    const script = [
      'dirs="$HOME/.icons ${XDG_DATA_HOME:-$HOME/.local/share}/icons";',
      'IFS=":"; for d in ${XDG_DATA_DIRS:-/usr/local/share:/usr/share}; do dirs="$dirs ${d%/}/icons"; done; unset IFS;',
      'for ext in svg png; do',
      '  for base in $dirs; do',
      '    [[ -d $base ]] && find "$base" \\( -path "*/apps/*" -o -path "*/devices/*" \\) -name "*.$ext" 2>/dev/null;',
      '  done;',
      '  find /usr/share/pixmaps -maxdepth 1 -name "*.$ext" 2>/dev/null;',
      'done'
    ].join(' ')
    console.assert(!script.includes("\n"), "iconIndexScanCommand: bash runs one line, not", script)
    console.assert(script.startsWith("dirs="), "iconIndexScanCommand: no directories to search", script)
    return script
  }

  function indexIconLine(path) {
    console.assert(typeof path === "string", "indexIconLine: takes a line, not", path)
    var value = String(path || "").trim()
    if (value.length === 0) return

    var slash = value.lastIndexOf("/")
    var file = slash >= 0 ? value.slice(slash + 1) : value
    var dot = file.lastIndexOf(".")
    var name = dot > 0 ? file.slice(0, dot) : file

    console.assert(!name.includes("/"), "indexIconLine: indexes a path", name)
    if (name.length > 0 && root.pendingIconIndex[name] === undefined)
      root.pendingIconIndex[name] = value
  }

  readonly property string sessionDesktops: [
    Quickshell.env("XDG_CURRENT_DESKTOP"), Quickshell.env("XDG_SESSION_DESKTOP"), Quickshell.env("DESKTOP_SESSION")
  ].filter(function(v) { return String(v || "").length > 0 }).join(":")

  function toplevelCount() {
    console.assert(root.launchSerial >= 0, "toplevelCount: the launches count backwards", root.launchSerial)
    console.assert(root.launchToplevelCount >= 0,
      "toplevelCount: compared with fewer windows than none", root.launchToplevelCount)
    try { return ToplevelManager.toplevels.values.length } catch (e) { return 0 }
  }

  function beginLaunchFeedback(name) {
    root.launchSerial++
    root.launchToplevelCount = root.toplevelCount()
    root.launchActiveToplevel = root.lastActiveToplevel
    root.launchName = String(name || "application")
    console.assert(launchTimeout.interval > launchDelay.interval,
      "beginLaunchFeedback: gives up before it says it waits", launchTimeout.interval)
    console.assert(root.launchName !== "", "beginLaunchFeedback: a launch without a name")
    launchDelay.restart()
    launchTimeout.restart()
  }

  function closeLaunchFeedback(serial) {
    console.assert(serial <= root.launchSerial, "closeLaunchFeedback: a launch yet to come", serial, root.launchSerial)
    if (serial !== root.launchSerial) return

    launchDelay.stop()
    launchTimeout.stop()
    console.assert(!launchDelay.running, "closeLaunchFeedback: would show a launch that is over", serial)

    if (root.launchOsdOpen) {
      Quickshell.execDetached(Paths.ipcCall("osd", "close"))
      root.launchOsdOpen = false
    }
  }

  // replaces the launching OSD in place: a close followed by a present could land in either order
  function failLaunchFeedback(serial, message) {
    console.assert(serial <= root.launchSerial, "failLaunchFeedback: a launch yet to come", serial, root.launchSerial)
    console.assert(message !== "", "failLaunchFeedback: a failure without a reason", serial)
    if (serial !== root.launchSerial) return
    launchDelay.stop()
    launchTimeout.stop()
    root.launchOsdOpen = false
    Quickshell.execDetached(Paths.ipcCall("osd", "present",
      JSON.stringify({ icon: "launch", message: message, duration: root.launchNoticeMs })))
  }

  function launchSettled() {
    console.assert(root.launchToplevelCount >= 0,
      "launchSettled: compared with fewer windows than none", root.launchToplevelCount)
    if (root.toplevelCount() > root.launchToplevelCount) return true
    var active = ToplevelManager.activeToplevel
    console.assert(active !== undefined, "launchSettled: the active window is unread")
    return active !== null && active !== root.launchActiveToplevel
  }

  function maybeFinishLaunchFeedback() {
    console.assert(!launchDelay.running || launchTimeout.running,
      "maybeFinishLaunchFeedback: a launch nobody gives up on", root.launchSerial)
    console.assert(root.launchSerial > 0 || !root.launchOsdOpen,
      "maybeFinishLaunchFeedback: shows a launch nobody made")
    if (!launchDelay.running && !launchTimeout.running && !root.launchOsdOpen) return
    if (root.launchSettled()) root.closeLaunchFeedback(root.launchSerial)
  }

  // a failed scan keeps the last hidden set and says why in the journal
  CollectedProcess {
    id: hiddenEntryScan
    command: [Paths.shellDir + "/services/hidden-entries.nu", root.sessionDesktops]
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        console.warn("hidden-entries.nu failed (exit " + exitCode + "):", hiddenEntryScan.errText.trim())
        return
      }
      root.desktopHiddenEntryIds = root.parseIdSet(hiddenEntryScan.outText)
      root.appsChanged()
    }
  }

  Process {
    id: iconIndexScan
    command: ["bash", "-c", root.iconIndexScanCommand()]
    stdout: SplitParser { onRead: function(line) { root.indexIconLine(line) } }
    onStarted: root.pendingIconIndex = ({})
    onExited: {
      root.iconIndex = root.pendingIconIndex
      root.appsChanged()
    }
  }

  Process {
    id: launchProc
    property int serial: 0
    onExited: function(code) {
      if (code !== 0) root.failLaunchFeedback(launchProc.serial, root.launchName + " failed to start")
    }
  }

  Timer {
    id: rescanDebounce
    interval: 750
    // a scan still running may have read the old entries: try again once it is done
    onTriggered: {
      if (iconIndexScan.running || hiddenEntryScan.running) {
        restart()
        return
      }
      iconIndexScan.running = true
      hiddenEntryScan.running = true
    }
  }

  WatchedFile {
    path: Paths.state + "/launcher.hides"
    onLoaded: {
      root.configuredHiddenEntryIds = root.parseIdSet(text())
      root.appsChanged()
    }
    onLoadFailed: {
      root.configuredHiddenEntryIds = ({})
      root.appsChanged()
    }
  }

  Connections {
    target: ToplevelManager.toplevels
    function onValuesChanged() {
      console.assert(root.launchToplevelCount >= 0,
        "onValuesChanged: compared with fewer windows than none", root.launchToplevelCount)
      root.maybeFinishLaunchFeedback()
      console.assert(root.launchName !== "" || !root.launchOsdOpen, "onValuesChanged: shows a launch without a name")
    }
  }

  Connections {
    target: ToplevelManager
    function onActiveToplevelChanged() {
      if (ToplevelManager.activeToplevel !== null) root.lastActiveToplevel = ToplevelManager.activeToplevel
      console.assert(root.lastActiveToplevel !== undefined, "onActiveToplevelChanged: the last window is unread")
      root.maybeFinishLaunchFeedback()
      console.assert(!root.launchOsdOpen || launchTimeout.running,
        "onActiveToplevelChanged: shows a launch nobody gives up on", root.launchName)
    }
  }

  Timer {
    id: launchDelay
    interval: 2000
    onTriggered: {
      if (root.launchSettled()) return
      root.launchOsdOpen = true
      Quickshell.execDetached(Paths.ipcCall("osd", "present",
        JSON.stringify({ icon: "launch", message: "Launching " + root.launchName + "...", duration: 0 })))
    }
  }

  Timer {
    id: launchTimeout
    interval: 15000
    // a tray-only app opens no window either, so the wording stays neutral
    onTriggered: {
      if (root.launchSettled()) root.closeLaunchFeedback(root.launchSerial)
      else root.failLaunchFeedback(root.launchSerial, "No window from " + root.launchName)
    }
  }

  Connections {
    target: DesktopEntries.applications
    function onValuesChanged() {
      rescanDebounce.restart()
      console.assert(rescanDebounce.running, "onValuesChanged: the new entries keep no icon")
      root.searchIndex = ({})
      console.assert(Object.keys(root.searchIndex).length === 0, "onValuesChanged: finds entries by their old names")
      root.appsChanged()
    }
  }

  Component.onCompleted: {
    root.lastActiveToplevel = ToplevelManager.activeToplevel
    hiddenEntryScan.running = true
    iconIndexScan.running = true
  }
}
