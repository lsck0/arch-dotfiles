pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import qs.Commons
import qs.Ui
import "../../notifications/components"

BarWidget {
  id: root
  moduleName: "notifications"
  barPriority: 65
  hoverPanel: true
  hoverFill: true

  readonly property var service: root.bar && root.bar.shellHost
    ? root.bar.shellHost.plugin("service.notifications") : null
  readonly property bool dndOn: service ? service.doNotDisturb : false
  // what switched it on when it was not the user: "OBS", "screen share", else ""
  readonly property string dndSource: service && service.dndSource ? service.dndSource : ""
  readonly property var history: service ? service.history : []
  readonly property double dndUntilMs: service ? service.dndUntilMs : 0
  readonly property var mutedApps: service ? service.mutedApps : []
  // the second duration chip: dnd until this hour, today while it is still ahead, else tomorrow
  readonly property int dndMorningHour: 8
  readonly property double seenMs: service ? service.historySeenMs : 0
  readonly property int unseenCount: history.filter(function(e) { return (e.timestamp || 0) > root.seenMs }).length

  // a history card shows bodyLinesCollapsed lines; one card at a time opens to bodyLinesExpanded
  readonly property int bodyLinesCollapsed: 3
  readonly property int bodyLinesExpanded: 30
  property string expandedKey: ""

  implicitWidth: button.implicitWidth

  // the entry named so, by its name, its id or the last part of a reverse-dns id
  function findEntry(name) {
    console.assert(typeof name === "string", "findEntry: takes an app's name, not", name)
    console.assert(name !== "", "findEntry: every app without a name would match")
    const want = name.toLowerCase()

    return DesktopEntries.applications.values.find(entry => {
      const id = String(entry.id || "").toLowerCase()
      return String(entry.name || "").toLowerCase() === want || id === want || id.split(".").pop() === want
    })
  }

  // as a popup opens: a running window of the app comes forward, its desktop entry launches only when none runs
  function openEntry(entry) {
    if (!entry || !root.service) return
    var launch = []

    for (const candidate of [entry.appIcon, entry.app]) {
      const id = String(candidate || "").trim()
      if (!id) continue
      const found = DesktopEntries.byId(id) || DesktopEntries.heuristicLookup(id) || root.findEntry(id)
      if (!found) continue
      launch = ["gtk-launch", found.id + ".desktop"]
      break
    }

    console.assert(Array.isArray(launch), "openEntry: the launch is no command", launch)
    console.assert(launch.length === 0 || launch[1].endsWith(".desktop"),
      "openEntry: gtk-launch takes a desktop file", launch)
    root.service.openEntry(entry, launch)
    root.closePanel()
  }

  function toggleDnd() {
    console.assert(!root.service || typeof root.service.doNotDisturb === "boolean",
      "toggleDnd: the service does not say what is on")
    console.assert(!root.service || root.service.history !== undefined,
      "toggleDnd: no notification service", root.service)
    if (root.service) root.service.setDoNotDisturb(!root.service.doNotDisturb)
  }

  function nextMorning() {
    var now = new Date()
    var at = new Date(now.getFullYear(), now.getMonth(), now.getDate(), root.dndMorningHour)
    if (at <= now) at.setDate(at.getDate() + 1)
    console.assert(at > now, "nextMorning: a morning that is over", at)
    console.assert(at - now <= 25 * 60 * 60 * 1000, "nextMorning: skips a morning", at)
    return at
  }

  function dndUntil(at) {
    console.assert(typeof at.getTime === "function", "dndUntil: takes a date, not", at)
    console.assert(at.getTime() > Date.now(), "dndUntil: ends before it starts", at)
    if (root.service) root.service.setDoNotDisturbUntil(at.getTime())
  }

  function timeText(ms) {
    console.assert(typeof ms === "number", "timeText: takes milliseconds, not", ms)
    console.assert(Util.timeFormat !== "", "timeText: an empty format shows the locale's", ms)
    return Qt.formatTime(new Date(ms), Util.timeFormat)
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.dndOn
      ? (root.unseenCount > 0 ? "\u{ec09}" : "\u{ec08}")
      : (root.unseenCount > 0 ? "\u{eb9a}" : "\u{eaa2}")
    useActiveColor: false
    tooltipText: (root.dndOn ? "Do not disturb :: " : "") + (root.unseenCount > 0 ? root.unseenCount + " new :: " : "")
      + Util.count(root.history.length, "recent notification") + " :: MMB dnd"
    onPressed: function(b) { if (b === Qt.MiddleButton) root.toggleDnd() }
  }

  Timer {
    interval: 30000
    running: panel.visible
    repeat: true
    triggeredOnStart: true
    onTriggered: panel.nowMs = Date.now()
  }

  HoverPanel {
    id: panel
    anchorWidget: root
    title: "Notifications"
    implicitWidth: Style.panelWidth.normal
    maxBodyHeight: Style.space(400)

    onOpened: if (root.service) root.service.refreshHistory()
    // seen once the panel closes again: while it is open the new ones are on screen
    onShownChanged: if (!shown) { if (root.service) root.service.historyMarkSeen(); root.expandedKey = "" }

    property double nowMs: Date.now()

    Column {
      id: content
      width: parent.width
      spacing: Style.spacing.xs

      PanelRow {
        width: parent.width
        label: "Do not disturb"
        trailing: !root.dndOn ? "" : root.dndSource !== "" ? "on :: " + root.dndSource
          : root.dndUntilMs > 0 ? "on :: until " + root.timeText(root.dndUntilMs) : ""
        stateMarker: true
        on: root.dndOn
        onActivated: root.toggleDnd()
      }

      Row {
        spacing: Style.spacing.xs

        Button {
          variant: "chip"
          focusable: true
          text: "For"
          suffix: " 1h"
          onClicked: root.dndUntil(new Date(Date.now() + 60 * 60 * 1000))
        }

        Button {
          variant: "chip"
          focusable: true
          text: "Until"
          suffix: " " + root.timeText(root.nextMorning().getTime())
          onClicked: root.dndUntil(root.nextMorning())
        }
      }

      Column {
        width: parent.width
        visible: root.mutedApps.length > 0
        spacing: Style.spacing.xs

        PanelSubHeader { text: "Muted"; suffix: "[" + root.mutedApps.length + "]" }

        Repeater {
          model: root.mutedApps

          PanelRow {
            required property string modelData
            width: parent.width
            upper: false
            label: modelData
            trailing: "unmute"
            onActivated: if (root.service) root.service.setAppMuted(modelData, false)
          }
        }
      }

      PanelSeparator {}

      Item {
        width: parent.width
        implicitHeight: Math.max(notifHeader.implicitHeight, clearButton.implicitHeight)

        PanelSectionHeader {
          id: notifHeader
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          text: "History"
          suffix: root.history.length > 0 ? "[" + root.history.length + "]" : ""
        }

        // destructive: armed, it takes the keyboard for Y/ENTER and N/ESC; a closed panel disarms it
        Button {
          id: clearButton
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          visible: root.history.length > 0
          variant: "chip"
          focusable: true
          confirm: panel.shown
          text: "Clear"
          onArmedChanged: if (armed) forceActiveFocus()

          onClicked: {
            if (root.service) root.service.clearHistory()
            root.closePanel()
          }
        }
      }

      KeyHints {
        width: parent.width
        visible: clearButton.armed
        hints: [["Y/ENTER", "clear"], ["N/ESC", "keep"]]
      }

      Label {
        visible: root.history.length === 0
        text: "> NO NOTIFICATIONS"
        dim: true
        caption: true
      }

      Repeater {
        model: root.history
        delegate: Column {
          id: entry
          required property var modelData
          readonly property string key: (modelData.originalId || 0) + ":" + (modelData.timestamp || 0)
          readonly property bool expanded: root.expandedKey === key
          // an opened card no longer cuts its body, and still needs its LESS
          readonly property bool bodyLong: card.truncated || expanded

          function toggleExpanded() {
            console.assert(key.includes(":"), "toggleExpanded: a key without its time", key)
            console.assert(expanded === (root.expandedKey === key), "toggleExpanded: shows the other state", key)
            root.expandedKey = expanded ? "" : key
          }

          width: content.width

          NotificationCard {
            id: card
            variant: "row"
            now: panel.nowMs
            bodyLines: entry.expanded ? root.bodyLinesExpanded : root.bodyLinesCollapsed
            width: parent.width
            app: entry.modelData.app || ""
            appIcon: entry.modelData.appIcon || ""
            summary: entry.modelData.summary || ""
            body: entry.modelData.body || ""
            image: entry.modelData.image || ""
            glyph: entry.modelData.glyph || ""
            urgency: entry.modelData.urgency !== undefined ? entry.modelData.urgency : 1
            timestamp: entry.modelData.timestamp || 0
            appMuted: root.mutedApps.indexOf(app) >= 0

            Keys.onSpacePressed: if (entry.bodyLong) entry.toggleExpanded()
            onCardClicked: root.openEntry(entry.modelData)
            onCloseRequested: if (root.service) root.service.removeEntry(entry.modelData.originalId || 0, entry.modelData.timestamp || 0)
            onMuteRequested: if (root.service) root.service.setAppMuted(app, !appMuted)
          }

          Button {
            visible: entry.bodyLong
            anchors.right: parent.right
            variant: "chip"
            text: entry.expanded ? "Less" : "More"
            onClicked: entry.toggleExpanded()
          }
        }
      }
    }
  }
}
