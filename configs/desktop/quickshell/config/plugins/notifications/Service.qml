pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Services.Notifications
import Quickshell.Hyprland
import qs.Commons
import qs.Ui
import "components"
import "NotificationLogic.js" as NotificationLogic

Item {
  id: service

  property var shell: null

  readonly property string stateDir: Paths.state + "/"
  readonly property string settingsPath: stateDir + "notifications.json"
  readonly property string popupStateDir: stateDir + "notifications/"
  readonly property string historyDir: popupStateDir + "history/"
  readonly property string imagesDir: popupStateDir + "images/"
  readonly property var imageSourceDirs: NotificationLogic.imageSourceDirs(Paths.home, Paths.runtimeDir)
  readonly property int barClearance: Style.bar.sizeHorizontal + Style.gapsOut
  readonly property int toastWidth: Style.space(420)

  property var liveRefs: ({})

  FileView {
    path: service.settingsPath
    blockLoading: true
    atomicWrites: true
    printErrors: false
    onAdapterUpdated: writeAdapter()

    JsonAdapter { // qmllint disable unresolved-type
      id: settings
      property bool dnd: false
      property bool dndByObs: false
      // a screen share (Discord, a browser) turned it on: Hyprland's screencast event, any portal share
      property bool dndByShare: false
      // the bell's news are entries newer than this: the history panel was last closed then
      property double historySeenMs: 0
      // a dnd the user set for a while ends then (epoch ms); 0 holds until switched off
      property double dndUntilMs: 0
      // apps whose toasts go straight to history, as under dnd, by the name the card shows
      property var mutedApps: []
    }
  }

  PersistentProperties {
    id: persisted
    reloadableId: "quickshell-notifications"
    property bool obsSession: false
    property int shareCount: 0
    // a share outlives a reload, not a restart: Hyprland never re-announces a running share and none can be queried
    onLoaded: if (settings.dndByShare && shareCount === 0) service.shareSync(false) // qmllint disable unqualified
  }

  readonly property alias doNotDisturb: settings.dnd
  readonly property alias historySeenMs: settings.historySeenMs
  readonly property alias dndUntilMs: settings.dndUntilMs
  readonly property alias mutedApps: settings.mutedApps
  // what holds it on when it was not the user
  readonly property string dndSource: settings.dndByObs ? "OBS" : settings.dndByShare ? "screen share" : "" // qmllint disable unqualified
  // the bar, OBS and a share change it here, not through toggle-dnd.nu: its readers (settings) still hear of it
  onDoNotDisturbChanged: ToggleEvents.changed("toggle-dnd.nu")

  function historyMarkSeen() {
    settings.historySeenMs = Date.now() // qmllint disable unqualified
  }

  function setDoNotDisturb(value) {
    settings.dndByObs = false // qmllint disable unqualified
    settings.dndByShare = false // qmllint disable unqualified
    settings.dndUntilMs = 0 // qmllint disable unqualified
    settings.dnd = !!value // qmllint disable unqualified
  }

  // dnd on until untilMs, as the panel's duration chips set it
  function setDoNotDisturbUntil(untilMs) {
    setDoNotDisturb(true)
    settings.dndUntilMs = untilMs // qmllint disable unqualified
  }

  // a timer's clock stops in suspend: checked each minute against the wall clock, a wake ends an overdue dnd
  readonly property int dndCheckMs: 60000

  function dndCheckIn() { return Math.max(1000, Math.min(dndCheckMs, dndUntilMs - Date.now())) }

  Timer {
    running: service.doNotDisturb && service.dndUntilMs > 0
    repeat: true
    onRunningChanged: if (running) interval = service.dndCheckIn()

    onTriggered: {
      if (Date.now() >= service.dndUntilMs) service.setDoNotDisturb(false)
      else interval = service.dndCheckIn()
    }
  }

  function appMuted(app) { return settings.mutedApps.indexOf(app) >= 0 } // qmllint disable unqualified

  function setAppMuted(app, muted) {
    if (!app || appMuted(app) === muted) return
    var apps = settings.mutedApps.filter(a => a !== app) // qmllint disable unqualified
    settings.mutedApps = muted ? apps.concat([app]) : apps // qmllint disable unqualified
  }

  // OBS and a share hold dnd together: held by one already, the other joins the hold, so the first to end leaves it on;
  // a hold never takes over a dnd the user set
  function dndHold(holder, other, holding) {
    if (holding) {
      if (!settings.dnd || settings[other]) { // qmllint disable unqualified
        settings[holder] = true // qmllint disable unqualified
        settings.dnd = true // qmllint disable unqualified
      }
      return
    }

    if (settings[holder] && !settings[other]) settings.dnd = false // qmllint disable unqualified
    settings[holder] = false // qmllint disable unqualified
  }

  function obsSync() {
    if (!ObsProcess.probed) return

    if (ObsProcess.running && !persisted.obsSession) {
      persisted.obsSession = true
      service.dndHold("dndByObs", "dndByShare", true)
    } else if (!ObsProcess.running) {
      service.dndHold("dndByObs", "dndByShare", false)
      persisted.obsSession = false
    }
  }

  // screencast events name no session, only its type, so a count tells the last share's end
  function shareSync(sharing) {
    persisted.shareCount = Math.max(0, persisted.shareCount + (sharing ? 1 : -1))
    if (sharing || persisted.shareCount === 0) service.dndHold("dndByShare", "dndByObs", sharing)
  }

  Connections {
    target: Hyprland

    function onRawEvent(event) {
      if (!event || String(event.name) !== "screencast") return
      service.shareSync(String(event.data).split(",")[0] === "1")
    }
  }

  Connections {
    target: ObsProcess
    function onRunningChanged() { service.obsSync() }
    function onProbedChanged() { service.obsSync() }
  }

  ListModel { id: popupModel }

  readonly property int historyLimit: Prefs.notificationHistoryMax

  property double popupNowMs: Date.now()

  Timer {
    interval: 20000
    running: popupModel.count > 0
    repeat: true
    triggeredOnStart: true
    onTriggered: service.popupNowMs = Date.now()
  }

  readonly property int msPerSecond: 1000
  // by urgency: low, normal, critical (0: until dismissed)
  readonly property var popupMinMs: [Prefs.notificationLowSeconds * msPerSecond, Prefs.notificationNormalSeconds * msPerSecond, 0]
  readonly property int popupMaxMs: Prefs.notificationMaxSeconds * msPerSecond

  // expireTimeout is the D-Bus value in ms (quickshell passes it through, its doc's seconds are wrong); -1 (server's
  // choice) and 0 (never) are stored as 0 and get the urgency's minimum
  function durationFor(urgency, expireTimeout) {
    var minMs = popupMinMs[urgency] ?? popupMinMs[NotificationUrgency.Normal]
    return minMs && Math.min(popupMaxMs, Math.max(minMs, Number(expireTimeout) || 0))
  }

  function isEphemeral(notification) {
    var transient = false
    try {
      transient = !!(notification.hints && notification.hints["transient"])
    } catch (e) {
    }
    return transient || NotificationLogic.isEphemeralApp(String(notification.appName || ""))
  }

  function entryOf(notification) {
    var id = String(notification.desktopEntry || "")
    return id ? DesktopEntries.byId(id) : null
  }

  function entryNameOf(notification) {
    var entry = entryOf(notification)
    return entry ? String(entry.name || "") : ""
  }

  function entryIconOf(notification) {
    var entry = entryOf(notification)
    var own = NotificationLogic.legacyIcon(notification.appIcon)
    if (own.length > 0 && Util.iconSource(own).length > 0) return ""
    return entry ? String(entry.icon || "") : ""
  }

  function snapshotOf(notification, originalId, timestamp) {
    return NotificationLogic.replacementSnapshot(notification, originalId, timestamp, entryNameOf(notification), entryIconOf(notification))
  }

  // recent alerts: {id, source, phrases, at}; ntfy alerts held for a telegram twin: {notification, until}
  property var recentAlerts: []
  property var heldAlerts: []

  // telegram wins: it closes an ntfy twin; while telegram runs an ntfy alert waits up to ALERT_HOLD_MS for its twin
  function alertTwinDropped(notification) {
    const source = NotificationLogic.alertSource(notification.appName)
    if (!source) return false
    const now = Date.now()
    const phrases = NotificationLogic.alertPhrases(notification.summary, notification.body)
    const recent = recentAlerts.filter(r => now - r.at < NotificationLogic.ALERT_TWIN_MS)
    const twin = recent.find(r => r.source !== source && NotificationLogic.alertTwins(r.phrases, phrases))
    recentAlerts = recent.concat([{ id: notification.id, source: source, phrases: phrases, at: now }])

    if (source === "telegram") {
      if (twin) {
        const held = heldAlerts.find(h => h.notification.id === twin.id)
        if (held) {
          heldAlerts = heldAlerts.filter(h => h !== held)
          held.notification.dismiss()
        } else if (liveRefs[twin.id]) {
          liveRefs[twin.id].dismiss()
        }
      }
      return false
    }

    if (twin) {
      notification.dismiss()
      return true
    }

    telegramProbe.waiting = telegramProbe.waiting.concat([notification])
    // closed while it waits: never shown, so no live ref outlives it
    notification.closed.connect(function() {
      telegramProbe.waiting = telegramProbe.waiting.filter(n => n !== notification)
      service.heldAlerts = service.heldAlerts.filter(h => h.notification !== notification)
    })
    telegramProbe.running = true

    return true
  }

  Process {
    id: telegramProbe
    property var waiting: []
    command: ["pgrep", "-xi", "telegram(-deskto(p)?)?"]
    onExited: function(code) {
      const batch = waiting
      waiting = []
      if (code !== 0) {
        batch.forEach(n => service.showNotification(n))
        return
      }
      const until = Date.now() + NotificationLogic.ALERT_HOLD_MS
      service.heldAlerts = service.heldAlerts.concat(batch.map(n => ({ notification: n, until: until })))
    }
  }

  Timer {
    interval: 1000
    repeat: true
    running: service.heldAlerts.length > 0

    onTriggered: {
      const now = Date.now()
      const due = service.heldAlerts.filter(h => h.until <= now)
      service.heldAlerts = service.heldAlerts.filter(h => h.until > now)
      due.forEach(h => service.showNotification(h.notification))
    }
  }

  function handleNotification(notification) {
    // tracked at once: an untracked notification is discarded when this handler returns, a held one included
    notification.tracked = true
    if (alertTwinDropped(notification)) return
    showNotification(notification)
  }

  function showNotification(notification) {
    notification.tracked = true
    var snapshot = NotificationLogic.snapshotOf(notification, Date.now(), entryNameOf(notification), entryIconOf(notification))
    var originalId = snapshot.originalId
    liveRefs[originalId] = notification
    notification.closed.connect(function() {
      if (service.liveRefs[originalId] !== notification) return
      delete service.liveRefs[originalId]
      Qt.callLater(function() { service.closePopupsByOriginalId(originalId) })
    })

    if ((service.doNotDisturb || appMuted(snapshot.app)) && !NotificationLogic.shouldBypassDnd(notification)) {
      if (isEphemeral(notification)) releaseSilenced(notification, originalId)
      else writeSilenced(notification, snapshot)
      return
    }

    persistPopupFile(snapshot)
    watchForUpdates(notification, snapshot)
    Qt.callLater(function() {
      if (service.liveRefs[originalId] !== notification) {
        service.retirePopupFileFor(snapshot)
        return
      }
      removePopupsByOriginalId(originalId, NotificationLogic.popupFileName(snapshot))
      popupModel.insert(0, snapshot)
      service.refreshPopup(notification, originalId, snapshot.timestamp)
    })
  }

  function writeSilenced(notification, written) {
    service.materializeImage(written, function(resolved) {
      service.writeEntryFile(resolved, service.historyDir, function() {
        if (service.liveRefs[resolved.originalId] !== notification) return
        var updated = null
        try {
          updated = service.snapshotOf(notification, resolved.originalId, resolved.timestamp)
        } catch (e) {
        }
        if (updated && NotificationLogic.popupRowChanged(written, updated)) {
          service.writeSilenced(notification, updated)
          return
        }
        service.releaseSilenced(notification, resolved.originalId)
      })
    })
  }

  function releaseSilenced(notification, originalId) {
    if (liveRefs[originalId] === notification) delete liveRefs[originalId]
    try {
      notification.tracked = false
    } catch (e) {
    }
  }

  readonly property var updateSignals: [
    "summaryChanged", "bodyChanged", "appNameChanged", "appIconChanged",
    "imageChanged", "urgencyChanged", "expireTimeoutChanged", "hintsChanged"
  ]

  function watchForUpdates(notification, snapshot) {
    function refresh() {
      service.refreshPopup(notification, snapshot.originalId, snapshot.timestamp)
    }

    for (let i = 0; i < updateSignals.length; i++) {
      let signal = notification[updateSignals[i]]
      if (signal && typeof signal.connect === "function") signal.connect(refresh)
    }

    // the buttons are read from the live notification, not a role: a replacement with new actions redraws them
    notification.actionsChanged.connect(function() { service.popupRevision++ })
  }

  function rowIndexOf(originalId, timestamp) {
    for (let i = 0; i < popupModel.count; i++) {
      let row = popupModel.get(i)
      if (row && row.originalId === originalId && row.timestamp === timestamp) return i
    }
    return -1
  }

  function refreshPopup(notification, originalId, timestamp) {
    if (service.liveRefs[originalId] !== notification) return

    var updated
    try {
      updated = service.snapshotOf(notification, originalId, timestamp)
    } catch (e) {
      return
    }

    var index = rowIndexOf(originalId, timestamp)
    if (index < 0 || !NotificationLogic.popupRowChanged(popupModel.get(index), updated)) return
    NotificationLogic.POPUP_ROLES.forEach(function(role) { popupModel.setProperty(index, role, updated[role]) })
    pendingPersists[NotificationLogic.popupFileName(updated)] = updated
    if (!persistTimer.running) persistTimer.start()
  }

  // a progress toast updates many times a second: its file is written at most once a window, with the last state
  property var pendingPersists: ({})

  Timer {
    id: persistTimer
    interval: 500

    onTriggered: {
      const due = service.pendingPersists
      service.pendingPersists = ({})
      // a toast closed meanwhile has had its file retired: writing it now would bring it back after a restart
      Object.values(due).forEach(function(snapshot) {
        if (service.rowIndexOf(snapshot.originalId, snapshot.timestamp) >= 0) service.persistPopupFile(snapshot)
      })
    }
  }

  function isRestoredRow(row) {
    return !!row && !!restoredPopups[NotificationLogic.popupFileName(row)]
  }

  function removePopupsByOriginalId(originalId, keepFileName) {
    for (let i = popupModel.count - 1; i >= 0; i--) {
      let row = popupModel.get(i)
      if (!row || row.originalId !== originalId) continue
      if (isRestoredRow(row)) continue
      if (NotificationLogic.popupFileName(row) !== keepFileName) deletePopupFileFor(row)
      popupModel.remove(i)
    }
  }

  function closePopupsByOriginalId(originalId) {
    if (service.liveRefs[originalId]) return

    for (let i = popupModel.count - 1; i >= 0; i--) {
      let row = popupModel.get(i)
      if (!row || row.originalId !== originalId || isRestoredRow(row)) continue
      retirePopupFileFor(row)
      popupModel.remove(i)
    }
  }

  function removePopup(index, reason) {
    if (index < 0 || index >= popupModel.count) return
    var entry = popupModel.get(index)
    var restored = isRestoredRow(entry)
    var ref = !restored && entry.originalId >= 0 ? liveRefs[entry.originalId] : null
    retirePopupFileFor(entry)
    if (restored) delete restoredPopups[NotificationLogic.popupFileName(entry)]
    popupModel.remove(index)

    try {
      if (ref && ref.tracked) {
        if (reason === "expire" && typeof ref.expire === "function") ref.expire()
        else ref.dismiss()
      }
    } catch (e) {
    }
  }

  // a folded group goes with its head: the head stands for every row under it
  function removePopupGroup(index) {
    for (let i = index + Math.max(1, groupSizeAt(index)) - 1; i >= index; i--) removePopup(i)
  }

  function clearPopups() {
    while (popupModel.count > 0) removePopup(0)
  }

  // the actions of the live notification behind the row, none for a restored row or a closed notification
  function liveActionsOf(entry) {
    var ref = entry && !isRestoredRow(entry) ? liveRefs[entry.originalId] : null
    try {
      return ref && ref.actions ? Array.from(ref.actions).filter(a => !!a) : []
    } catch (e) {
      return []
    }
  }

  // true when the live notification behind the row has the action and it was invoked
  function invokeLiveAction(entry, identifier) {
    var action = liveActionsOf(entry).find(a => String(a.identifier) === identifier)
    try {
      if (action) action.invoke()
    } catch (e) {
      console.warn("invoke " + identifier + " failed:", e)
      return false
    }

    return !!action
  }

  function invokePopupDefault(index) {
    if (index < 0 || index >= popupModel.count) return
    openEntry(popupModel.get(index), [])
    removePopupGroup(index)
  }

  // a popup's or history row's open: its own link, else the live notification's default action, else a running
  // window of its app, else launchArgv (the bar history's desktop entry; empty launches nothing)
  function openEntry(entry, launchArgv) {
    var argv = NotificationLogic.parseExecArgv(entry.execArgv)
    if (argv) Quickshell.execDetached(["uwsm-app", "--"].concat(argv))
    else if (!invokeLiveAction(entry, "default")) focusApp(String(entry.app || ""), launchArgv)
  }

  function focusApp(app, launchArgv) {
    if (!app && launchArgv.length === 0) return
    focusAppProc.command = ["bash", "-c",
      "app=$1; shift; addr=; " +
      "[[ -n $app ]] && addr=$(hyprctl clients -j | jq -r --arg app \"$app\" " +
      "'[.[] | select((.class // \"\") | ascii_downcase | contains($app | ascii_downcase))][0].address // empty'); " +
      "if [[ -n $addr ]]; then hyprctl dispatch \"hl.dsp.focus({ window = 'address:$addr' })\"; " +
      "elif (( $# > 0 )); then exec uwsm-app -- \"$@\"; fi",
      "--", app].concat(launchArgv)
    focusAppProc.running = true
  }

  Process { id: focusAppProc }

  property var restoredPopups: ({})
  property ProcessQueue fileJobQueue: ProcessQueue {
    onRunItem: function (item) {
      if (item.historyRefresh) service.historyRefreshQueued = false
      service.fileJob = item
      fileJobProc.command = item.command
      fileJobProc.running = true
    }
  }
  property var fileJob: null
  // the bar's history: the popup and history files, newest first, re-read after every file job that touched them
  property var history: []

  // a queued refresh reads the files after every job queued before it, so one waiting is enough
  property bool historyRefreshQueued: false

  function enqueueFileJob(command, done, quiet, historyRefresh) {
    fileJobQueue.enqueue({ command: command, done: done || null, quiet: !!quiet, historyRefresh: !!historyRefresh })
  }

  function refreshHistory() {
    if (historyRefreshQueued) return
    historyRefreshQueued = true
    enqueueFileJob(["bash", "-c", "shopt -s nullglob; files=(\"$1\"/*.json \"$2\"/*.json); (( ${#files[@]} )) && awk 1 \"${files[@]}\"; true",
      "--", popupStateDir, historyDir],
      function(raw) { service.history = NotificationLogic.historyList(raw) }, true, true)
  }

  Process {
    id: fileJobProc
    stdout: StdioCollector { id: fileJobOut; waitForEnd: true }
    stderr: StdioCollector { id: fileJobErr; waitForEnd: true }

    onExited: function(exitCode) {
      if (exitCode !== 0) console.warn("notifications: file job failed (exit " + exitCode + "):", fileJobErr.text.trim())

      var done = service.fileJob.done
      var touchedFiles = !service.fileJob.quiet && service.fileJob.command.some(function(arg) {
        return String(arg).indexOf(service.popupStateDir) === 0
      })
      service.fileJob = null
      if (touchedFiles) service.refreshHistory()
      try {
        if (done) done(fileJobOut.text)
      } catch (e) {
        console.warn("notifications: file job callback failed:", e)
      }
      service.fileJobQueue.done()
    }
  }

  function readEntryFiles(dir, done) {
    enqueueFileJob(["bash", "-c", "awk 1 \"$1\"/*.json 2>/dev/null || true", "--", dir], done)
  }

  readonly property int imageBytesMax: 5 * 1024 * 1024
  readonly property string copyImagesScript:
    "while (( $# >= 2 )); do\n" +
    "  if [[ -f $1 ]] && timeout 5 head -c " + (imageBytesMax + 1) + " -- \"$1\" > \"$2.tmp\" 2>/dev/null &&\n" +
    "     (( $(stat -c%s -- \"$2.tmp\") <= " + imageBytesMax + " )) && [[ $(file -b --mime-type -- \"$2.tmp\") == image/* ]]; then\n" +
    "    mv -f -- \"$2.tmp\" \"$2\"\n" +
    "  else rm -f -- \"$2.tmp\"; [[ -f $2 ]] || json=${json//\"\\\"file://$2\\\"\"/'\"\"'}; fi\n" +
    "  shift 2\n" +
    "done\n"

  readonly property string trimScript:
    "ls -1 \"$dir\" 2>/dev/null | sort -n | head -n \"-$keep\" | while IFS= read -r stale; do rm -f \"$dir/$stale\" \"$imgs/${stale%.json}\"-*; done"

  function writeEntryFile(entry, dir, done) {
    var persistable = NotificationLogic.persistablePopup(entry, imagesDir, imageSourceDirs)
    var command = ["bash", "-c",
      "dir=\"$1\" keep=\"$2\" name=\"$3\" json=\"$4\" imgs=\"$5\"\n" +
      "shift 5\n" +
      "mkdir -p \"$dir\" \"$imgs\" || exit 1\n" +
      copyImagesScript +
      "printf '%s\\n' \"$json\" > \"$dir/$name\" || exit 1\n" +
      (dir === historyDir ? trimScript : ""), "--",
      dir,
      String(historyLimit),
      NotificationLogic.popupFileName(entry),
      NotificationLogic.serializePopup(persistable.entry),
      imagesDir]
    persistable.copies.forEach(function(copy) { command.push(copy.from, copy.to) })
    enqueueFileJob(command, done)
  }

  function persistPopupFile(snapshot) {
    if (snapshot.transient) return
    service.materializeImage(snapshot, function(resolved) { service.writeEntryFile(resolved, service.popupStateDir) })
  }

  function materializeImage(snapshot, done) {
    var url = String((snapshot && snapshot.image) || "")

    // an image:// url lives only as long as its notification: once closed, its handle is gone
    if (url.indexOf("image://") !== 0 || !service.liveRefs[snapshot.originalId] || service.grabs.length >= service.grabsMax) {
      done(snapshot)
      return
    }

    // grabbed once the grab window is mapped
    var saver = imageSaverComponent.createObject(service, { source: url })

    if (!saver) {
      done(snapshot)
      return
    }

    service.grabs = service.grabs.concat([{ snapshot: snapshot, done: done, saver: saver, started: false }])
    service.grabsStart()
  }

  readonly property int grabsMax: 16
  // loaded images waiting for the grab window or being grabbed in it; the window is mapped only while there are any
  property var grabs: []

  function grabsStart() {
    if (!imageGrabWindow.backingWindowVisible) return
    service.grabs.filter(g => !g.started).forEach(function(grab) {
      grab.started = true
      grab.saver.parent = imageGrabWindow.contentItem
      service.grabRun(grab)
    })
  }

  function grabFinish(grab, resolved) {
    grab.saver.destroy()
    service.grabs = service.grabs.filter(g => g !== grab)
    grab.done(resolved)
  }

  function grabRun(grab) {
    var outPath = service.imagesDir + NotificationLogic.imageStem(grab.snapshot) + "-materialized.png"

    function finish() {
      if (grab.saver.status !== Image.Ready) {
        service.grabFinish(grab, grab.snapshot)
        return
      }
      var grabbed = grab.saver.grabToImage(function(grabResult) {
        var ok = false
        try {
          ok = grabResult.saveToFile(outPath)
        } catch (e) {
        }
        service.grabFinish(grab, ok ? Object.assign({}, grab.snapshot, { image: "file://" + outPath }) : grab.snapshot)
      })
      if (!grabbed) service.grabFinish(grab, grab.snapshot)
    }

    if (grab.saver.status === Image.Ready || grab.saver.status === Image.Error) finish()
    else grab.saver.statusChanged.connect(finish)
  }

  PanelWindow {
    id: imageGrabWindow

    visible: service.grabs.length > 0
    screen: Quickshell.screens.length > 0 ? Quickshell.screens[0] : null
    implicitWidth: 1
    implicitHeight: 1
    color: "transparent"
    anchors { top: true; left: true }
    exclusionMode: ExclusionMode.Ignore
    mask: Region {}
    WlrLayershell.namespace: "quickshell-notification-image-grab"
    WlrLayershell.layer: WlrLayer.Background
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    onBackingWindowVisibleChanged: if (backingWindowVisible) service.grabsStart()
  }

  Component {
    id: imageSaverComponent

    // loaded at once, while its notification still holds the image: an app often closes it right after sending
    Image {
      visible: false
      asynchronous: false
      cache: false
    }
  }

  function deletePopupFileFor(row) {
    enqueueFileJob(["bash", "-c",
      "rm -f \"$1/$2.json\" \"$3/$2\"-*", "--",
      popupStateDir, NotificationLogic.imageStem(row), imagesDir])
  }

  function archivePopupFileFor(row) {
    enqueueFileJob(["bash", "-c",
      "dir=\"$1\" keep=\"$2\" imgs=\"$5\"\n" +
      // no file: the entry was cleared or removed, or its image is still being grabbed
      "[[ -e $4/$3 ]] || exit 0\n" +
      "mkdir -p \"$dir\" && mv -f \"$4/$3\" \"$dir/$3\" || exit 1\n" +
      trimScript, "--",
      historyDir,
      String(historyLimit),
      NotificationLogic.popupFileName(row),
      popupStateDir,
      imagesDir])
  }

  function retirePopupFileFor(row) {
    if (NotificationLogic.archivesOnClose(row)) archivePopupFileFor(row)
    else deletePopupFileFor(row)
  }

  function clearHistory() {
    service.history = []
    clearPopups()
    // the history also reads popup files no shown popup owns, so they go too
    enqueueFileJob(["bash", "-c", "rm -f \"$1\"/*.json \"$2\"/*.json \"$3\"/*", "--", popupStateDir, historyDir, imagesDir])
  }

  function removeEntry(originalId, timestamp) {
    var row = { originalId: originalId, timestamp: timestamp }
    service.history = service.history.filter(function(e) { return e.originalId !== originalId || e.timestamp !== timestamp })
    enqueueFileJob(["bash", "-c",
      "rm -f \"$1/$3.json\" \"$2/$3.json\" \"$4/$3\"-*", "--",
      popupStateDir, historyDir, NotificationLogic.imageStem(row), imagesDir])
    removePopup(rowIndexOf(originalId, timestamp))
  }

  function sweepOrphanImages() {
    enqueueFileJob(["bash", "-c",
      "for img in \"$3\"/*; do\n" +
      "  [[ -e $img ]] || continue\n" +
      "  [[ $img == *.tmp ]] && { rm -f -- \"$img\"; continue; }\n" +
      "  stem=\"${img##*/}\"\n" +
      "  stem=\"${stem%-*}\"\n" +
      "  [[ -e $1/$stem.json || -e $2/$stem.json ]] || rm -f \"$img\"\n" +
      "done", "--", popupStateDir, historyDir, imagesDir])
  }

  function restorePopups(raw) {
    var now = Date.now()
    var live = []
    NotificationLogic.parsePopupFiles(raw).forEach(function(entry) {
      var duration = service.durationFor(entry.urgency, entry.expireTimeout)
      if (NotificationLogic.popupExpired(entry, duration, now)) {
        service.retirePopupFileFor(entry)
        return
      }
      if (duration > 0) {
        entry.deadline = now + duration
        service.persistPopupFile(entry)
        delete entry.deadline
      }
      live.push(entry)
    })

    Qt.callLater(function() {
      live.forEach(function(entry) {
        if (service.rowIndexOf(entry.originalId, entry.timestamp) >= 0) return
        service.restoredPopups[NotificationLogic.popupFileName(entry)] = true
        popupModel.append(entry)
      })
    })
  }

  Component.onCompleted: {
    enqueueFileJob(["mkdir", "-p", service.popupStateDir, service.historyDir, service.imagesDir])
    readEntryFiles(service.popupStateDir, service.restorePopups)
    sweepOrphanImages()
  }

  IpcHandler {
    target: "notifications"

    // the new state, on or off, as isDnd answers it
    function setDnd(value: string): string {
      var word = String(value).toLowerCase()
      var on = ["true", "1", "on", "yes"].indexOf(word) >= 0
      if (!on && ["false", "0", "off", "no"].indexOf(word) < 0) return "bad value " + JSON.stringify(value) + ", want on or off"
      service.setDoNotDisturb(on)
      return isDnd()
    }

    function isDnd(): string {
      return service.doNotDisturb ? "on" : "off"
    }

    // closes every toast on screen, a critical one included, into history
    function dismissAll(): string {
      service.clearPopups()
      return "ok"
    }
  }

  NotificationServer {
    keepOnReload: false
    imageSupported: true
    actionsSupported: true
    bodyMarkupSupported: true
    bodyHyperlinksSupported: true
    persistenceSupported: true

    onNotification: function(notification) {
      service.handleNotification(notification)
    }
  }

  readonly property var focusedScreen: {
    var focused = Hyprland.focusedMonitor
    var name = focused ? focused.name : service.shell ? service.shell.mainScreenName : ""
    return Util.screenNamed(name) || Quickshell.screens[0] || null
  }

  property var popupScreen: null

  // a bar panel over the toast column hides toasts; countdowns run on, so only criticals and ones with time left return
  readonly property var popupBar: shell && popupScreen ? shell.barFor(popupScreen) : null
  // notification_position in mod.nu: the toast column's corner below the bar
  readonly property bool toastsLeft: Prefs.notificationPosition === "left"

  readonly property bool panelOverToasts: {
    var panel = popupBar ? popupBar.activePanelWindow : null
    if (!panel || !panel.visible) return false
    if (service.toastsLeft) return panel.screenRect.x < Style.gapsOut + toastWidth
    return panel.screenRect.x + panel.screenRect.width > popupBar.width - Style.gapsOut - toastWidth
  }

  property int popupRevision: 0
  // a toast's delegate is rebuilt with its window, so its countdown lives here
  property var toastClocks: ({})

  Connections {
    target: popupModel

    function onCountChanged() {
      service.popupRevision++
      if (popupModel.count > 0) {
        releaseTimer.stop()
        if (!service.popupScreen) service.popupScreen = service.focusedScreen
      } else {
        service.toastClocks = ({})
        releaseTimer.restart()
      }
    }
  }

  Timer {
    id: releaseTimer
    interval: Style.motion.exit + 16
    onTriggered: if (popupModel.count === 0) service.popupScreen = null
  }

  // every row's toast size and the count past the cap (NotificationLogic.toastLayout)
  readonly property var toastLayout: {
    void service.popupRevision
    var rows = []
    for (let i = 0; i < popupModel.count; i++) {
      let row = popupModel.get(i)
      rows.push({ app: row.app, urgency: row.urgency })
    }
    return NotificationLogic.toastLayout(rows, NotificationLogic.TOAST_COUNT_MAX)
  }

  function groupSizeAt(i) {
    var size = service.toastLayout.sizes[i]
    return size === undefined ? 1 : size
  }

  // the rows past the cap wait in the history panel
  function openHistory() {
    if (service.popupBar) service.popupBar.panelClick("notifications")
  }

  function actionsFor(originalId, timestamp) {
    var index = rowIndexOf(originalId, timestamp)
    if (index < 0) return []
    return liveActionsOf(popupModel.get(index))
      .filter(a => a.identifier !== "default" && String(a.text || "").length > 0 && !NotificationLogic.isHiddenAction(a.identifier, a.text))
      .map(a => ({ id: String(a.identifier), text: String(a.text) }))
  }

  function invokeAction(index, identifier) {
    if (index < 0 || index >= popupModel.count) return
    invokeLiveAction(popupModel.get(index), identifier)
    removePopupGroup(index)
  }

  // mapped on every screen from the start: same-layer surfaces stack by map order, so later overlays lie above
  // only the toast column: top to bottom on its side, one toast wide plus the edge gap
  Variants {
    model: Quickshell.screens

    PanelWindow {
      id: popupWindow
      required property var modelData
      readonly property bool active: modelData === service.popupScreen
      screen: modelData

      WlrLayershell.namespace: "quickshell-notifications"
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
      exclusionMode: ExclusionMode.Ignore
      color: "transparent"

      anchors { top: true; bottom: true; left: service.toastsLeft; right: !service.toastsLeft }
      // a leaving toast slides one width toward the middle, which on the left side is inside the screen
      implicitWidth: service.toastWidth + Style.gapsOut + (service.toastsLeft ? service.toastWidth : 0)

      mask: Region { item: popupWindow.active && !service.panelOverToasts ? popupInput : null }

      // the toasts' own rectangle: the list spans the whole column, the input region only what it shows
      Item {
        id: popupInput
        x: popupList.x
        y: popupList.y
        width: popupList.width
        height: Math.min(popupList.contentHeight, popupList.height)
      }

      ToastList {
        id: popupList
        opacity: service.panelOverToasts ? 0 : 1
        anchors.right: service.toastsLeft ? undefined : parent.right
        anchors.left: service.toastsLeft ? parent.left : undefined
        anchors.top: parent.top
        anchors.topMargin: service.barClearance
        anchors.rightMargin: Style.gapsOut
        anchors.leftMargin: Style.gapsOut
        width: service.toastWidth
        // full column, not contentHeight: a toast-tall view skips the displaced move past its bottom, toasts overlap
        height: parent.height - service.barClearance - Style.gapsOut
        interactive: false
        spacing: 0
        model: popupWindow.active ? popupModel : null

        // the whole column holds while the pointer is on it, so no toast expires and shifts another under a click
        HoverHandler { id: stackHover }

        footer: Item {
          width: popupList.width
          height: visible ? moreRow.height : 0
          visible: popupWindow.active && service.toastLayout.hidden > 0

          GlassCard {
            anchors.fill: parent
            scanlines: false
          }

          PanelRow {
            id: moreRow
            width: parent.width
            label: "More"
            trailing: "+" + service.toastLayout.hidden
            onActivated: service.openHistory()
          }
        }

        delegate: Item {
          id: cardSlot
          required property int index
          required property int originalId
          required property string app
          required property string appIcon
          required property string summary
          required property string body
          required property string image
          required property string glyph
          required property int urgency
          required property double expireTimeout
          required property double timestamp

          readonly property int groupSize: index >= 0 ? service.groupSizeAt(index) : 1
          readonly property bool folded: groupSize === 0

          width: popupList.width
          height: folded ? 0 : card.implicitHeight + Style.spacing.sm
          visible: !folded

          readonly property real lifetime: service.durationFor(cardSlot.urgency, cardSlot.expireTimeout)
          readonly property real quarterMs: cardSlot.lifetime / card.gaugeSegments
          property real remainingMs: cardSlot.lifetime
          property double resumedAtMs: Date.now()
          readonly property bool ticking: cardSlot.lifetime > 0 && !stackHover.hovered && cardSlot.index >= 0
          readonly property int segmentsLeft: cardSlot.lifetime > 0
            ? Math.max(0, Math.ceil(cardSlot.remainingMs / cardSlot.quarterMs - 0.001)) : 0

          readonly property string clockKey: cardSlot.originalId + ":" + cardSlot.timestamp

          function saveClock() {
            service.toastClocks[cardSlot.clockKey] = { remainingMs: cardSlot.remainingMs, resumedAtMs: cardSlot.ticking ? cardSlot.resumedAtMs : 0 }
          }

          function restartLifetime() {
            cardSlot.remainingMs = cardSlot.lifetime
            cardSlot.resumedAtMs = Date.now()
            cardSlot.saveClock()
            expiryTimer.interval = Math.max(1, cardSlot.quarterMs)
            if (cardSlot.ticking) expiryTimer.restart()
          }

          function nextStepMs() {
            var below = (cardSlot.segmentsLeft - 1) * cardSlot.quarterMs
            return Math.max(1, cardSlot.remainingMs - below)
          }

          onTickingChanged: {
            if (cardSlot.ticking) {
              cardSlot.resumedAtMs = Date.now()
              expiryTimer.interval = cardSlot.nextStepMs()
              expiryTimer.restart()
            } else {
              expiryTimer.stop()
              cardSlot.remainingMs = Math.max(1, cardSlot.remainingMs - (Date.now() - cardSlot.resumedAtMs))
            }
            cardSlot.saveClock()
          }
          onLifetimeChanged: cardSlot.restartLifetime()
          onSummaryChanged: cardSlot.restartLifetime()
          onBodyChanged: cardSlot.restartLifetime()
          onImageChanged: cardSlot.restartLifetime()

          Timer {
            id: expiryTimer
            interval: cardSlot.quarterMs
            onTriggered: {
              cardSlot.remainingMs = Math.max(0, (cardSlot.segmentsLeft - 1) * cardSlot.quarterMs)
              cardSlot.resumedAtMs = Date.now()
              if (cardSlot.remainingMs <= 0) {
                if (cardSlot.index >= 0) service.removePopup(cardSlot.index, "expire")
                return
              }
              cardSlot.saveClock()
              interval = cardSlot.nextStepMs()
              restart()
            }
          }

          Component.onCompleted: {
            var clock = service.toastClocks[cardSlot.clockKey]
            if (clock && cardSlot.lifetime > 0)
              cardSlot.remainingMs = clock.resumedAtMs ? Math.max(1, clock.remainingMs - (Date.now() - clock.resumedAtMs)) : clock.remainingMs
            cardSlot.saveClock()
            if (cardSlot.ticking) { expiryTimer.interval = cardSlot.nextStepMs(); expiryTimer.start() }
          }
          Component.onDestruction: {
            if (service.rowIndexOf(cardSlot.originalId, cardSlot.timestamp) >= 0) return
            delete service.toastClocks[cardSlot.clockKey]
          }

          NotificationCard {
            id: card
            anchors.right: parent.right
            visible: !cardSlot.folded
            app: cardSlot.app
            appIcon: cardSlot.appIcon
            summary: cardSlot.summary
            body: cardSlot.body
            image: cardSlot.image
            urgency: cardSlot.urgency
            timestamp: cardSlot.timestamp
            now: service.popupNowMs
            glyph: cardSlot.glyph
            groupCount: Math.max(1, cardSlot.groupSize)
            segmentsLeft: cardSlot.segmentsLeft
            lifetimeMs: cardSlot.lifetime
            remainingMs: cardSlot.remainingMs
            ticking: cardSlot.ticking
            actions: { void service.popupRevision; return service.actionsFor(cardSlot.originalId, cardSlot.timestamp) }

            onCloseRequested: if (cardSlot.index >= 0) service.removePopupGroup(cardSlot.index)
            onCardClicked: if (cardSlot.index >= 0) service.invokePopupDefault(cardSlot.index)
            onActionInvoked: function(identifier) { if (cardSlot.index >= 0) service.invokeAction(cardSlot.index, identifier) }
          }
        }
      }
    }
  }
}
