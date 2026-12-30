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
    // a write still under way loads its older values back into the adapter and undoes the assignment that follows it
    blockWrites: true
    printErrors: false
    onAdapterUpdated: writeAdapter()

    JsonAdapter { // qmllint disable unresolved-type
      id: settings
      // on for any of the four below; NotificationLogic.dndAfter keeps them together
      property bool dnd: false
      property bool dndOwn: false
      property bool dndByObs: false
      // a screen share (Discord, a browser) turned it on: Hyprland's screencast event, any portal share
      property bool dndByShare: false
      property bool dndByFocus: false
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
  readonly property string dndSource: NotificationLogic.dndIsOwn(settings) ? "" // qmllint disable unqualified
    : settings.dndByObs ? "OBS" : settings.dndByShare ? "screen share" : settings.dndByFocus ? "focus mode" : "" // qmllint disable unqualified
  // the bar, OBS and a share change it here, not through toggle-dnd.nu: its readers (settings) still hear of it
  onDoNotDisturbChanged: ToggleEvents.changed("toggle-dnd.nu")

  function historyMarkSeen() {
    settings.historySeenMs = Date.now() // qmllint disable unqualified
    console.assert(service.historySeenMs > 0, "historyMarkSeen: the seen history stays news", service.historySeenMs)
  }

  function dndApply(changes) {
    const next = NotificationLogic.dndAfter(settings, changes) // qmllint disable unqualified
    console.assert(typeof next.dnd === "boolean", "dndApply: neither on nor off", next.dnd)
    // dnd last: its readers find what holds it in place
    for (const key of Object.keys(next)) if (key !== "dnd") settings[key] = next[key] // qmllint disable unqualified
    settings.dnd = next.dnd // qmllint disable unqualified
    console.assert(service.doNotDisturb === next.dnd, "dndApply: the state is not kept", next.dnd)
    console.assert(service.dndUntilMs === 0 || service.doNotDisturb, "dndApply: an end for a dnd that is off", service.dndUntilMs)
  }

  // my own switch: on joins whatever holds dnd, off ends that too
  function setDoNotDisturb(value) {
    console.assert(typeof value === "boolean", "setDoNotDisturb: neither on nor off", value)
    dndApply(value ? { dndOwn: true, dndUntilMs: 0 } : { dndOwn: false, dndByObs: false, dndByShare: false, dndByFocus: false })
    console.assert(service.dndSource === "", "setDoNotDisturb: a hold keeps the dnd I set", service.dndSource)
    console.assert(service.dndUntilMs === 0, "setDoNotDisturb: the end of an earlier dnd ends this one", service.dndUntilMs)
    console.assert(service.doNotDisturb === value, "setDoNotDisturb: the state asked for is not kept", value)
  }

  // dnd on until untilMs, as the panel's duration chips set it
  function setDoNotDisturbUntil(untilMs) {
    console.assert(Number.isFinite(untilMs), "setDoNotDisturbUntil: no time to end at", untilMs)
    console.assert(untilMs > Date.now(), "setDoNotDisturbUntil: an end that is over", untilMs)
    dndApply({ dndOwn: true, dndUntilMs: untilMs })
    console.assert(service.doNotDisturb, "setDoNotDisturbUntil: an end for a dnd that is off", untilMs)
    console.assert(service.dndUntilMs === untilMs, "setDoNotDisturbUntil: the end is not kept", service.dndUntilMs)
  }

  // a timer's clock stops in suspend: checked each minute against the wall clock, a wake ends an overdue dnd
  readonly property int dndCheckMs: 60000

  function dndCheckIn() {
    console.assert(service.dndUntilMs > 0, "dndCheckIn: a check for an end that is not set", service.dndUntilMs)
    console.assert(service.doNotDisturb, "dndCheckIn: a check for a dnd that is off")
    const waitMs = Math.max(1000, Math.min(dndCheckMs, dndUntilMs - Date.now()))
    console.assert(waitMs <= dndCheckMs, "dndCheckIn: a wake waits longer than a minute for its check", waitMs)
    return waitMs
  }

  Timer {
    running: service.doNotDisturb && service.dndUntilMs > 0
    repeat: true
    onRunningChanged: if (running) interval = service.dndCheckIn()

    onTriggered: {
      if (Date.now() >= service.dndUntilMs) service.dndApply({ dndOwn: false })
      else interval = service.dndCheckIn()
    }
  }

  function appMuted(app) { return settings.mutedApps.indexOf(app) >= 0 } // qmllint disable unqualified

  function setAppMuted(app, muted) {
    console.assert(typeof muted === "boolean", "setAppMuted: neither muted nor heard", muted)
    console.assert(typeof app === "string", "appMuted: the app's name is no text", typeof app)
    if (!app || appMuted(app) === muted) return
    var apps = settings.mutedApps.filter(a => a !== app) // qmllint disable unqualified
    settings.mutedApps = muted ? apps.concat([app]) : apps // qmllint disable unqualified
    console.assert(appMuted(app) === muted, "setAppMuted: the app is as loud as before", app)
    console.assert(service.mutedApps.indexOf(app) === service.mutedApps.lastIndexOf(app), "setAppMuted: the app is muted twice", app)
  }

  // a hold ends only itself: another one, or a dnd I set, goes on
  function dndHold(holder, holding) {
    console.assert(NotificationLogic.DND_HOLDS.indexOf(holder) >= 0, "dndHold: no such holder", holder)
    console.assert(typeof holding === "boolean", "dndHold: neither held nor let go", holding)
    dndApply({ [holder]: holding })
    console.assert(!holding || service.doNotDisturb, "dndHold: toasts show during a hold", holder)
  }

  function obsSync() {
    if (!ObsProcess.probed) return

    if (ObsProcess.running && !persisted.obsSession) {
      persisted.obsSession = true
      service.dndHold("dndByObs", true)
    } else if (!ObsProcess.running) {
      service.dndHold("dndByObs", false)
      persisted.obsSession = false
    }
    console.assert(persisted.obsSession === ObsProcess.running, "obsSync: the session kept is not the one that runs", persisted.obsSession)
  }

  // screencast events name no session, only its type, so a count tells the last share's end
  function shareSync(sharing) {
    console.assert(typeof sharing === "boolean", "shareSync: neither a start nor an end", sharing)
    persisted.shareCount = Math.max(0, persisted.shareCount + (sharing ? 1 : -1))
    if (sharing || persisted.shareCount === 0) service.dndHold("dndByShare", sharing)
    console.assert(persisted.shareCount > 0 || service.dndSource !== "screen share", "shareSync: an ended share still holds dnd")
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
    console.assert(typeof urgency === "number", "durationFor: the urgency is no number", urgency)
    console.assert(popupMinMs[NotificationUrgency.Critical] === 0,
      "durationFor: a critical toast closes on its own", popupMinMs[NotificationUrgency.Critical])
    var minMs = popupMinMs[urgency] ?? popupMinMs[NotificationUrgency.Normal]
    const durationMs = minMs && Math.min(popupMaxMs, Math.max(minMs, Number(expireTimeout) || 0))
    console.assert(durationMs <= popupMaxMs, "durationFor: a sender keeps its toast past the limit", durationMs)
    return durationMs
  }

  function isEphemeral(notification) {
    console.assert(!!notification, "isEphemeral: no notification")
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
    const snapshot = NotificationLogic.replacementSnapshot(notification, originalId, timestamp, entryNameOf(notification), entryIconOf(notification))
    console.assert(snapshot.originalId === originalId, "snapshotOf: the update goes to another toast", snapshot.originalId)
    console.assert(snapshot.timestamp === timestamp, "snapshotOf: the update names another file", snapshot.timestamp)
    return snapshot
  }

  // recent alerts: {id, source, phrases, at}; ntfy alerts held for a telegram twin: {notification, until}
  property var recentAlerts: []
  property var heldAlerts: []

  // telegram wins: it closes an ntfy twin; while telegram runs an ntfy alert waits up to ALERT_HOLD_MS for its twin
  function alertTwinDropped(notification) {
    console.assert(notification.tracked, "alertTwinDropped: the server drops it when the handler returns", notification.id)
    console.assert(heldAlerts.every(h => h.notification !== notification), "alertTwinDropped: it is held already", notification.id)
    const source = NotificationLogic.alertSource(notification.appName)
    if (!source) return false
    const now = Date.now()
    console.assert(recentAlerts.every(r => Array.isArray(r.phrases)), "alertTwinDropped: an alert kept without its phrases", recentAlerts.length)
    const phrases = NotificationLogic.alertPhrases(notification.summary, notification.body)
    const recent = recentAlerts.filter(r => now - r.at < NotificationLogic.ALERT_TWIN_MS)
    const twin = recent.find(r => r.source !== source && NotificationLogic.alertTwins(r.phrases, phrases))
    recentAlerts = recent.concat([{ id: notification.id, source: source, phrases: phrases, at: now }])

    if (source === "telegram") {
      if (twin) {
        const held = heldAlerts.find(h => h.notification.id === twin.id)
        if (held) {
          heldAlerts = heldAlerts.filter(h => h !== held)
          console.assert(heldAlerts.every(h => h.notification.id !== twin.id), "alertTwinDropped: the twin is held twice", twin.id)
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
    console.assert(telegramProbe.waiting.filter(n => n === notification).length === 1, "alertTwinDropped: it would be shown twice", notification.id)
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
      console.assert(batch.every(n => n.tracked), "telegramProbe: a closed alert still waits", batch.length)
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
      console.assert(due.every(h => h.notification.tracked), "heldAlerts: a closed alert is shown", due.length)
      due.forEach(h => service.showNotification(h.notification))
    }
  }

  function handleNotification(notification) {
    console.assert(notification.id > 0, "handleNotification: a notification without its id", notification.id)
    // tracked at once: an untracked notification is discarded when this handler returns, a held one included
    notification.tracked = true
    if (alertTwinDropped(notification)) return
    showNotification(notification)
  }

  function showNotification(notification) {
    console.assert(service.heldAlerts.every(h => h.notification !== notification), "showNotification: shown while it is still held", notification.id)
    notification.tracked = true
    var snapshot = NotificationLogic.snapshotOf(notification, Date.now(), entryNameOf(notification), entryIconOf(notification))
    var originalId = snapshot.originalId
    console.assert(originalId === notification.id, "showNotification: its close would miss the toast", originalId)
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

    console.assert(service.rowIndexOf(originalId, snapshot.timestamp) < 0, "showNotification: the toast is on screen already", originalId)
    persistPopupFile(snapshot)
    watchForUpdates(notification, snapshot)
    Qt.callLater(function() {
      if (service.liveRefs[originalId] !== notification) {
        service.retirePopupFileFor(snapshot)
        return
      }
      removePopupsByOriginalId(originalId, NotificationLogic.popupFileName(snapshot))
      popupModel.insert(0, snapshot)
      console.assert(service.rowIndexOf(originalId, snapshot.timestamp) === 0, "showNotification: the new toast is not the first", originalId)
      console.assert(!service.restoredPopups[NotificationLogic.popupFileName(snapshot)],
        "showNotification: a new toast counts as restored, without its actions", originalId)
      service.refreshPopup(notification, originalId, snapshot.timestamp)
    })
  }

  function writeSilenced(notification, written) {
    console.assert(service.rowIndexOf(written.originalId, written.timestamp) < 0, "writeSilenced: a silenced toast is on screen", written.originalId)
    console.assert(!written.transient, "writeSilenced: a transient toast goes to disk", written.originalId)
    console.assert(service.liveRefs[written.originalId] === notification,
      "writeSilenced: the notification is not held until its file is written", written.originalId)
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
    console.assert(notification !== null, "releaseSilenced: nothing to let go", originalId)
    console.assert(!service.liveRefs[originalId] || service.liveRefs[originalId].id === originalId,
      "releaseSilenced: another toast's notification is held under this id", originalId)
    if (liveRefs[originalId] === notification) delete liveRefs[originalId]
    console.assert(!service.liveRefs[originalId], "releaseSilenced: a second notification lives under this id", originalId)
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
    console.assert(service.liveRefs[snapshot.originalId] === notification,
      "watchForUpdates: the updates of a closed notification", snapshot.originalId)
    console.assert(updateSignals.every(name => notification[name] !== undefined),
      "watchForUpdates: a signal Quickshell does not have", snapshot.originalId)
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
    console.assert(typeof originalId === "number", "rowIndexOf: the id is no number", originalId)
    console.assert(typeof timestamp === "number", "rowIndexOf: the time is no number", timestamp)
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
    console.assert(!NotificationLogic.popupRowChanged(popupModel.get(index), updated), "refreshPopup: a role keeps its old value", originalId)
    console.assert(popupModel.get(index).originalId === originalId, "refreshPopup: the row became another toast's", originalId)
    pendingPersists[NotificationLogic.popupFileName(updated)] = updated
    if (!persistTimer.running) persistTimer.start()
    console.assert(persistTimer.running, "refreshPopup: the new state is never written", originalId)
  }

  // a progress toast updates many times a second: its file is written at most once a window, with the last state
  property var pendingPersists: ({})

  Timer {
    id: persistTimer
    interval: 500

    onTriggered: {
      const due = service.pendingPersists
      service.pendingPersists = ({})
      console.assert(Object.keys(due).length > 0, "persistTimer: nothing to write")
      console.assert(Object.keys(due).every(name => name === NotificationLogic.popupFileName(due[name])),
        "persistTimer: a state goes to another toast's file", Object.keys(due))
      // a toast closed meanwhile has had its file retired: writing it now would bring it back after a restart
      Object.values(due).forEach(function(snapshot) {
        if (service.rowIndexOf(snapshot.originalId, snapshot.timestamp) >= 0) service.persistPopupFile(snapshot)
      })
    }
  }

  function isRestoredRow(row) {
    console.assert(!row || typeof row.originalId === "number", "isRestoredRow: no row of the model")
    return !!row && !!restoredPopups[NotificationLogic.popupFileName(row)]
  }

  function removePopupsByOriginalId(originalId, keepFileName) {
    console.assert(keepFileName.slice(-5) === ".json", "removePopupsByOriginalId: no file to keep", keepFileName)
    for (let i = popupModel.count - 1; i >= 0; i--) {
      let row = popupModel.get(i)
      if (!row || row.originalId !== originalId) continue
      if (isRestoredRow(row)) continue
      if (NotificationLogic.popupFileName(row) !== keepFileName) deletePopupFileFor(row)
      popupModel.remove(i)
    }
    const kept = Array.from({ length: popupModel.count }, (_, i) => popupModel.get(i))
    console.assert(kept.every(row => row.originalId !== originalId || isRestoredRow(row)),
      "removePopupsByOriginalId: an older toast of the notification stays", originalId)
  }

  function closePopupsByOriginalId(originalId) {
    if (service.liveRefs[originalId]) return
    const before = popupModel.count

    for (let i = popupModel.count - 1; i >= 0; i--) {
      let row = popupModel.get(i)
      if (!row || row.originalId !== originalId || isRestoredRow(row)) continue
      retirePopupFileFor(row)
      popupModel.remove(i)
    }
    console.assert(before - popupModel.count <= 1, "closePopupsByOriginalId: one notification had two toasts", before - popupModel.count)
  }

  function removePopup(index, reason) {
    console.assert(reason === undefined || reason === "expire", "removePopup: no such reason", reason)
    if (index < 0 || index >= popupModel.count) return
    const before = popupModel.count
    var entry = popupModel.get(index)
    const fileName = NotificationLogic.popupFileName(entry)
    var restored = isRestoredRow(entry)
    var ref = !restored && entry.originalId >= 0 ? liveRefs[entry.originalId] : null
    console.assert(!ref || ref.id === entry.originalId, "removePopup: the notification is another toast's", index)
    retirePopupFileFor(entry)
    if (restored) delete restoredPopups[fileName]
    popupModel.remove(index)
    console.assert(!service.restoredPopups[fileName], "removePopup: the mark outlives its restored toast", fileName)
    console.assert(popupModel.count === before - 1, "removePopup: more than its own toast went", popupModel.count)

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
    console.assert(Number.isInteger(index), "removePopupGroup: the index is no integer", index)
    console.assert(index + groupSizeAt(index) <= popupModel.count, "removePopupGroup: the group reaches past the last toast", index)
    console.assert(service.toastLayout.sizes.length === popupModel.count,
      "removePopupGroup: the group sizes are those of an older column", service.toastLayout.sizes.length)
    const size = Math.max(1, groupSizeAt(index))
    const before = popupModel.count
    for (let i = index + size - 1; i >= index; i--) removePopup(i)
    console.assert(before - popupModel.count === size, "removePopupGroup: not the whole group went", before - popupModel.count)
  }

  function clearPopups() {
    while (popupModel.count > 0) removePopup(0)
    console.assert(Object.keys(service.restoredPopups).length === 0,
      "clearPopups: a mark outlives its restored toast", Object.keys(service.restoredPopups).length)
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
    console.assert(!!entry, "invokeLiveAction: no row to act on", identifier)
    console.assert(identifier !== "", "invokeLiveAction: no action named")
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
    console.assert(index < popupModel.count, "invokePopupDefault: the opened toast went before its group", index)
    removePopupGroup(index)
  }

  // a popup's or history row's open: its own link, else the live notification's default action, else a running
  // window of its app, else launchArgv (the bar history's desktop entry; empty launches nothing)
  function openEntry(entry, launchArgv) {
    console.assert(!!entry, "openEntry: nothing to open")
    console.assert(Array.isArray(launchArgv), "openEntry: the launch is no argument list", typeof launchArgv)
    var argv = NotificationLogic.parseExecArgv(entry.execArgv)
    console.assert(!argv || argv[0] === "xdg-open", "openEntry: a sender runs a program of its own", argv && argv[0])
    if (argv) Quickshell.execDetached(["uwsm-app", "--"].concat(argv))
    else if (!invokeLiveAction(entry, "default")) focusApp(String(entry.app || ""), launchArgv)
  }

  function focusApp(app, launchArgv) {
    console.assert(launchArgv.every(word => typeof word === "string"), "focusApp: an argument that is no text", launchArgv.length)
    console.assert(launchArgv[0] !== "", "focusApp: a launch of no program", launchArgv.length)
    if (!app && launchArgv.length === 0) return
    focusAppProc.command = ["bash", "-c",
      "app=$1; shift; addr=; " +
      "[[ -n $app ]] && addr=$(hyprctl clients -j | jq -r --arg app \"$app\" " +
      "'[.[] | select((.class // \"\") | ascii_downcase | contains($app | ascii_downcase))][0].address // empty'); " +
      "if [[ -n $addr ]]; then hyprctl dispatch \"hl.dsp.focus({ window = 'address:$addr' })\"; " +
      "elif (( $# > 0 )); then exec uwsm-app -- \"$@\"; fi",
      "--", app].concat(launchArgv)
    console.assert(focusAppProc.command.length === 5 + launchArgv.length,
      "focusApp: the script reads its arguments shifted", focusAppProc.command.length)
    focusAppProc.running = true
  }

  Process { id: focusAppProc }

  property var restoredPopups: ({})
  property ProcessQueue fileJobQueue: ProcessQueue {
    onRunItem: function (item) {
      console.assert(service.fileJob === null, "fileJobQueue: a job starts over the one that runs", item.command[0])
      console.assert(!item.historyRefresh || service.historyRefreshQueued, "fileJobQueue: a refresh nobody queued")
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
    console.assert(command.every(word => typeof word === "string"), "enqueueFileJob: an argument that is no text", command[0])
    console.assert(!done || typeof done === "function", "enqueueFileJob: the callback cannot be called", typeof done)
    console.assert(!historyRefresh || quiet, "enqueueFileJob: a refresh that asks for the next one")
    console.assert(!historyRefresh || done, "enqueueFileJob: the files are read again for nobody")
    fileJobQueue.enqueue({ command: command, done: done || null, quiet: !!quiet, historyRefresh: !!historyRefresh })
  }

  function refreshHistory() {
    console.assert(service.historyDir !== service.popupStateDir, "refreshHistory: every entry would be read twice", service.historyDir)
    if (historyRefreshQueued) return
    historyRefreshQueued = true
    enqueueFileJob(["bash", "-c", "shopt -s nullglob; files=(\"$1\"/*.json \"$2\"/*.json); (( ${#files[@]} )) && awk 1 \"${files[@]}\"; true",
      "--", popupStateDir, historyDir],
      function(raw) {
        service.history = NotificationLogic.historyList(raw)
        service.toastFilesCheck()
      }, true, true)
  }

  // a file job failed since the shell started: a toast may lack its file, which is no bug of the queue
  property bool fileJobFailed: false

  // the toasts on screen against the files just read; a write still queued or waiting for its image is not in them yet
  function toastFilesCheck() {
    if (fileJobFailed || grabs.length > 0 || fileJobQueue.items.length > 0) return
    const files = new Set(service.history.map(entry => NotificationLogic.popupFileName(entry)))
    const rows = Array.from({ length: popupModel.count }, (_, i) => popupModel.get(i))
    const names = rows.map(row => NotificationLogic.popupFileName(row))
    const lost = names.filter((name, i) => !rows[i].transient && !files.has(name))
    console.assert(lost.length === 0, "toastFilesCheck: a toast on screen has no file", lost)
    console.assert(new Set(names).size === names.length, "toastFilesCheck: two toasts share a file", names)
    console.assert(Object.keys(service.restoredPopups).every(name => names.includes(name)),
      "toastFilesCheck: a restored toast's mark has no toast", Object.keys(service.restoredPopups))
  }

  Process {
    id: fileJobProc
    stdout: StdioCollector { id: fileJobOut; waitForEnd: true }
    stderr: StdioCollector { id: fileJobErr; waitForEnd: true }

    onExited: function(exitCode) {
      console.assert(service.fileJob !== null, "fileJobProc: the end of no job", exitCode)
      if (exitCode !== 0) {
        console.warn("notifications: file job failed (exit " + exitCode + "):", fileJobErr.text.trim())
        service.fileJobFailed = true
      }

      var done = service.fileJob.done
      var touchedFiles = !service.fileJob.quiet && service.fileJob.command.some(function(arg) {
        return String(arg).indexOf(service.popupStateDir) === 0
      })
      service.fileJob = null
      if (touchedFiles) service.refreshHistory()
      console.assert(!touchedFiles || service.historyRefreshQueued, "fileJobProc: the bar keeps the history of before the job", exitCode)
      try {
        if (done) done(fileJobOut.text)
      } catch (e) {
        console.warn("notifications: file job callback failed:", e)
      }
      service.fileJobQueue.done()
    }
  }

  function readEntryFiles(dir, done) {
    console.assert(dir === popupStateDir || dir === historyDir, "readEntryFiles: no dir of entries", dir)
    console.assert(typeof done === "function", "readEntryFiles: the entries are read for nobody", typeof done)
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
    console.assert(dir === popupStateDir || dir === historyDir, "writeEntryFile: no dir of entries", dir)
    console.assert(!entry.transient, "writeEntryFile: a transient toast goes to disk", entry.originalId)
    console.assert(historyLimit > 0, "writeEntryFile: the trim takes the entry just written", historyLimit)
    console.assert(NotificationLogic.popupFileName(entry).indexOf("/") < 0,
      "writeEntryFile: the file is not in its dir", NotificationLogic.popupFileName(entry))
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
    console.assert(command.length === 9 + 2 * persistable.copies.length, "writeEntryFile: the script reads its arguments shifted", command.length)
    enqueueFileJob(command, done)
  }

  function persistPopupFile(snapshot) {
    console.assert(snapshot.timestamp > 0, "persistPopupFile: a file without its time", snapshot.originalId)
    if (snapshot.transient) return
    service.materializeImage(snapshot, function(resolved) { service.writeEntryFile(resolved, service.popupStateDir) })
  }

  function materializeImage(snapshot, done) {
    console.assert(typeof done === "function", "materializeImage: the image is saved for nobody", typeof done)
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
    console.assert(service.grabs.length <= service.grabsMax, "materializeImage: more grabs than allowed", service.grabs.length)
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
    console.assert(service.grabs.every(g => g.started), "grabsStart: a grab waits for a window that is there", service.grabs.length)
  }

  function grabFinish(grab, resolved) {
    console.assert(service.grabs.includes(grab), "grabFinish: a grab ends twice", grab.snapshot.originalId)
    console.assert(resolved.originalId === grab.snapshot.originalId, "grabFinish: the image comes with another toast", resolved.originalId)
    console.assert(resolved.timestamp === grab.snapshot.timestamp, "grabFinish: the image comes with another file", resolved.timestamp)
    grab.saver.destroy()
    service.grabs = service.grabs.filter(g => g !== grab)
    grab.done(resolved)
  }

  function grabRun(grab) {
    console.assert(grab.started, "grabRun: a grab outside its turn", grab.snapshot.originalId)
    console.assert(!!grab.saver.parent, "grabRun: the image is in no window", grab.snapshot.originalId)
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
    console.assert(/^\d+(\.\d+)?-\d+$/.test(NotificationLogic.imageStem(row)),
      "deletePopupFileFor: the pattern takes other toasts' files", NotificationLogic.imageStem(row))
    enqueueFileJob(["bash", "-c",
      "rm -f \"$1/$2.json\" \"$3/$2\"-*", "--",
      popupStateDir, NotificationLogic.imageStem(row), imagesDir])
  }

  function archivePopupFileFor(row) {
    console.assert(NotificationLogic.archivesOnClose(row), "archivePopupFileFor: a toast that is not kept goes to history", row.originalId)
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
    console.assert(row.timestamp !== undefined, "retirePopupFileFor: a row without the time in its file's name", row.originalId)
    if (NotificationLogic.archivesOnClose(row)) archivePopupFileFor(row)
    else deletePopupFileFor(row)
  }

  function clearHistory() {
    console.assert([popupStateDir, historyDir, imagesDir].every(dir => dir.charAt(0) === "/"),
      "clearHistory: the dirs to empty are not absolute", popupStateDir)
    service.history = []
    clearPopups()
    // the history also reads popup files no shown popup owns, so they go too
    enqueueFileJob(["bash", "-c", "rm -f \"$1\"/*.json \"$2\"/*.json \"$3\"/*", "--", popupStateDir, historyDir, imagesDir])
    console.assert(popupModel.count === 0, "clearHistory: a toast stays without its file", popupModel.count)
  }

  function removeEntry(originalId, timestamp) {
    var row = { originalId: originalId, timestamp: timestamp }
    service.history = service.history.filter(function(e) { return e.originalId !== originalId || e.timestamp !== timestamp })
    enqueueFileJob(["bash", "-c",
      "rm -f \"$1/$3.json\" \"$2/$3.json\" \"$4/$3\"-*", "--",
      popupStateDir, historyDir, NotificationLogic.imageStem(row), imagesDir])
    removePopup(rowIndexOf(originalId, timestamp))
    console.assert(service.rowIndexOf(originalId, timestamp) < 0, "removeEntry: the removed entry is still on screen", originalId)
  }

  function sweepOrphanImages() {
    console.assert(popupModel.count === 0, "sweepOrphanImages: the sweep takes the image of a toast being written", popupModel.count)
    console.assert(service.grabs.length === 0, "sweepOrphanImages: the sweep takes an image being grabbed", service.grabs.length)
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
    console.assert(typeof raw === "string", "restorePopups: the files are no text", typeof raw)
    console.assert(Object.keys(restoredPopups).length === 0, "restorePopups: the toasts are restored twice", Object.keys(restoredPopups).length)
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

    console.assert(live.every(entry => entry.deadline === undefined), "restorePopups: a toast carries an earlier session's deadline", live.length)
    Qt.callLater(function() {
      live.forEach(function(entry) {
        if (service.rowIndexOf(entry.originalId, entry.timestamp) >= 0) return
        service.restoredPopups[NotificationLogic.popupFileName(entry)] = true
        popupModel.append(entry)
      })
      console.assert(live.every(entry => service.rowIndexOf(entry.originalId, entry.timestamp) >= 0),
        "restorePopups: a restored toast is not on screen", live.length)
      console.assert(Object.keys(service.restoredPopups).length <= popupModel.count,
        "restorePopups: a mark without its toast", Object.keys(service.restoredPopups).length)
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
      var on = NotificationLogic.switchWord(value)
      if (on === null) return "bad value " + JSON.stringify(value) + ", want on or off"
      service.setDoNotDisturb(on)
      console.assert(service.doNotDisturb === on, "setDnd: the caller hears the old state", on)
      return isDnd()
    }

    // toggle-focus.nu's hold; the answer is setDnd's, and stays on after an off while something else holds it
    function setFocusDnd(value: string): string {
      var on = NotificationLogic.switchWord(value)
      if (on === null) return "bad value " + JSON.stringify(value) + ", want on or off"
      service.dndHold("dndByFocus", on)
      console.assert(!on || service.doNotDisturb, "setFocusDnd: focus starts with toasts", on)
      console.assert(on || service.dndSource !== "focus mode", "setFocusDnd: an ended focus still holds dnd", on)
      return isDnd()
    }

    function isDnd(): string {
      return service.doNotDisturb ? "on" : "off"
    }

    // closes every toast on screen, a critical one included, into history
    function dismissAll(): string {
      service.clearPopups()
      console.assert(popupModel.count === 0, "dismissAll: the caller hears ok with toasts on screen", popupModel.count)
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
        console.assert(!releaseTimer.running, "popupModel: the screen is taken from the toasts on it", popupModel.count)
        if (!service.popupScreen) service.popupScreen = service.focusedScreen
      } else {
        service.toastClocks = ({})
        releaseTimer.restart()
        console.assert(releaseTimer.running, "popupModel: an empty column keeps its screen")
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
    console.assert(size === undefined || size >= 0, "groupSizeAt: a negative group", size)
    return size === undefined ? 1 : size
  }

  // the rows past the cap wait in the history panel
  function openHistory() {
    console.assert(service.toastLayout.hidden > 0, "openHistory: the row is clicked with nothing hidden", service.toastLayout.hidden)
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
    console.assert(index < popupModel.count, "invokeAction: the toast went before its group", index)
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
            console.assert(cardSlot.remainingMs >= 0, "saveClock: less than no time left", cardSlot.remainingMs)
            service.toastClocks[cardSlot.clockKey] = { remainingMs: cardSlot.remainingMs, resumedAtMs: cardSlot.ticking ? cardSlot.resumedAtMs : 0 }
          }

          function restartLifetime() {
            cardSlot.remainingMs = cardSlot.lifetime
            cardSlot.resumedAtMs = Date.now()
            cardSlot.saveClock()
            expiryTimer.interval = Math.max(1, cardSlot.quarterMs)
            if (cardSlot.ticking) expiryTimer.restart()
            console.assert(!cardSlot.ticking || expiryTimer.running, "restartLifetime: the toast never expires", cardSlot.originalId)
          }

          function nextStepMs() {
            console.assert(cardSlot.lifetime > 0, "nextStepMs: a countdown of a toast that stays", cardSlot.originalId)
            var below = (cardSlot.segmentsLeft - 1) * cardSlot.quarterMs
            const stepMs = Math.max(1, cardSlot.remainingMs - below)
            console.assert(isFinite(stepMs), "nextStepMs: a timer without its interval", stepMs)
            return stepMs
          }

          onTickingChanged: {
            if (cardSlot.ticking) {
              cardSlot.resumedAtMs = Date.now()
              expiryTimer.interval = cardSlot.nextStepMs()
              expiryTimer.restart()
              console.assert(expiryTimer.running, "onTickingChanged: a toast let go never expires", cardSlot.originalId)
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
              console.assert(cardSlot.ticking, "expiryTimer: a toast held by the pointer counts down", cardSlot.originalId)
              const nextMs = Math.max(0, (cardSlot.segmentsLeft - 1) * cardSlot.quarterMs)
              console.assert(nextMs < cardSlot.remainingMs, "expiryTimer: the countdown stands still", nextMs)
              cardSlot.remainingMs = nextMs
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
