pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "agents"
  barPriority: 15
  hoverPanel: true
  hoverFill: true

  property bool received: false
  property var usage: ({})
  property string errorText: ""
  property real updatedMs: 0
  readonly property int staleAfterMs: usageProc.intervalMs * 2
  readonly property int sessionResetGraceMs: 5 * 1000
  property bool sessionResetPassed: false

  // some plans have no 5h session window: the api sends no session header, the script a dash
  readonly property bool hasSession: typeof usage.u_session === "number"
  readonly property int sessionPct: hasSession && !sessionResetPassed ? usage.u_session : 0
  readonly property int weekPct: Number(usage.u_week) || 0
  readonly property int worstPct: Math.max(sessionPct, weekPct)
  readonly property int worstPctShown: Math.min(100, worstPct)
  readonly property string worstWhich: hasSession && sessionPct >= weekPct ? "S" : "W"
  readonly property int tightPct: 80
  readonly property bool tight: worstPct >= tightPct
  readonly property bool hasUsage: usage.t_total !== undefined && usage.t_total !== ""
  // a machine that runs no agent has nothing to show: no limit touched and no message this week
  readonly property bool used: hasUsage && (worstPct > 0 || usage.t_messages > 0 || usage.w_messages > 0)
  readonly property var models: ["m1", "m2", "m3"].filter(rank => usage[rank + "_name"])
    .map(rank => ({ name: usage[rank + "_name"], tokens: usage[rank + "_tokens"], cost: usage[rank + "_cost"] }))

  // the panel's day, taken on each open and each usage update, so a reset reads right past midnight
  property string today: new Date().toDateString()
  onUsageChanged: today = new Date().toDateString()

  // the session reset in the shell's own clock format; a day prefix once it is not today
  readonly property string sessionResetText: {
    const at = Number(usage.u_reset_at) || 0
    if (at <= 0) return usage.u_reset || ""
    const when = new Date(at * 1000)
    const sameDay = when.toDateString() === root.today
    return Qt.formatDateTime(when, sameDay ? Util.timeFormat : Util.dayFormat + " " + Util.timeFormat)
  }

  // off the stream: hidden while OBS is live or its state unknown, like the desktop's agenda and notes
  visible: used && !ObsProcess.live

  implicitWidth: trigger.implicitWidth + Style.bar.itemPaddingX * 2

  JsonProcess {
    id: usageProc
    command: [Paths.barWidget("agent-usage.nu")]
    intervalMs: 45 * 60 * 1000
    minAgeMs: 60 * 1000
    onParsed: function (data) {
      root.received = true
      root.errorText = data && data.error ? String(data.error) : ""
      if (root.errorText) return
      root.usage = data
      root.sessionResetPassed = false
      sessionResetTimer.arm()
      if (!root.hasUsage) return
      root.updatedMs = Date.now()
    }
    onFailed: function (error) { root.received = true; root.errorText = "bad json" }
  }

  // the 5h window ends on its own clock, not on the next poll: zero the session and fetch the fresh window then
  Timer {
    id: sessionResetTimer

    function arm() {
      console.assert(root.sessionResetGraceMs > 0,
        "arm: would fetch before the window is over", root.sessionResetGraceMs)
      const at = Number(root.usage.u_reset_at) || 0
      stop()
      if (at <= 0) return
      const leftMs = at * 1000 + root.sessionResetGraceMs - Date.now()
      console.assert(!running, "arm: the last window's timer still runs", leftMs)

      // a reset already past at the fetch: that window is over, and fetching again at once would loop on the answer
      if (leftMs <= 0) {
        root.sessionResetPassed = true
        return
      }

      interval = leftMs
      start()
    }

    onTriggered: {
      root.sessionResetPassed = true
      usageProc.run()
    }
  }

  BarTrigger {
    id: trigger
    glyph: "\u{ee0d}"
    glyphColor: root.tight ? Colors.urgent : Colors.bar.text

    Label {
      anchors.verticalCenter: parent.verticalCenter
      visible: root.hasUsage
      text: root.worstWhich + " " + root.worstPctShown + "%"
      color: root.tight ? Colors.urgentText : Colors.bar.text
      font.letterSpacing: Style.displayTracking
      layer.enabled: Style.fx.glow > 0
      layer.effect: Glow { shadowColor: root.tight ? Colors.urgent : Style.fx.glowColor }
    }

    DataState {
      anchors.verticalCenter: parent.verticalCenter
      loading: usageProc.running
      error: root.errorText
      updatedMs: root.updatedMs
      staleAfterMs: root.staleAfterMs
    }
  }

  HoverPanel {
    anchorWidget: root
    title: "Claude Code"

    onOpened: {
      root.today = new Date().toDateString()
      usageProc.refresh()
    }

    implicitWidth: Style.panelWidth.normal

    Column {
      width: parent.width
      spacing: Style.spacing.sm

      StatRow {
        // a failed refresh shows over older data too: the figures below are then the last good ones
        visible: !root.received || root.errorText !== ""
        label: "Status"
        value: root.errorText ? "x ERR " + root.errorText : "--"
        valueColor: root.errorText !== "" ? Colors.urgentText : Colors.menu.text
      }

      Column {
        width: parent.width
        visible: root.hasUsage
        spacing: Style.spacing.sm

        // the bar's worst figure is the larger of these two rows
        PanelSectionHeader { text: "Limits" }

        StatRow {
          visible: !!root.usage.sub
          label: "Plan"
          value: root.usage.sub ? root.usage.sub + " " + (root.usage.tier || "") : ""
        }

        MetricRow {
          visible: root.hasSession
          valueBeside: true
          label: "Session"
          value: root.sessionPct + "%"
          note: root.sessionResetText ? "resets " + root.sessionResetText : ""
          fraction: Math.min(1, root.sessionPct / 100)
          tint: root.sessionPct >= root.tightPct ? Colors.urgent : Colors.menu.text
        }

        MetricRow {
          valueBeside: true
          label: "7D"
          value: root.weekPct + "%"
          fraction: Math.min(1, root.weekPct / 100)
          tint: root.weekPct >= root.tightPct ? Colors.urgent : Colors.menu.text
        }

        PanelSeparator {}
        PanelSectionHeader { text: "Today" }
        StatRow { label: "Tokens"; value: root.usage.t_total || "--"; note: root.usage.t_cost || "" }
        StatRow { label: "In / out"; value: (root.usage.t_input || "--") + " / " + (root.usage.t_output || "--") }
        StatRow { label: "Cache r/w"; value: (root.usage.t_cache_r || "--") + " / " + (root.usage.t_cache_w || "--") }

        StatRow {
          label: "Messages"
          value: String(root.usage.t_messages === undefined ? "--" : root.usage.t_messages)
          note: Util.count(root.usage.t_sessions || 0, "session")
        }

        StatRow {
          visible: (root.usage.active || 0) > 0
          label: "Active now"
          value: String(root.usage.active)
        }

        // the week reads apart from today only once it holds another day
        Column {
          width: parent.width
          visible: root.usage.w_messages !== root.usage.t_messages
          spacing: Style.spacing.sm
          PanelSeparator {}
          PanelSectionHeader { text: "Week" }
          StatRow { label: "Tokens"; value: root.usage.w_tokens || "--"; note: root.usage.w_cost || "" }

          StatRow {
            label: "Messages"
            value: String(root.usage.w_messages === undefined ? "--" : root.usage.w_messages)
            note: Util.count(root.usage.w_sessions || 0, "session")
          }

          StatRow {
            visible: String(root.usage.spark || "").length > 1
            label: "Daily"
            value: root.usage.spark || ""
            note: (root.usage.streak || 0) + "d streak"
          }

          StatRow {
            visible: !!root.usage.top_project
            label: "Top project"
            value: root.usage.top_project || ""
          }
        }

        Column {
          width: parent.width
          visible: root.models.length > 0
          spacing: Style.spacing.sm

          PanelSeparator {}
          PanelSectionHeader { text: "Models"; suffix: root.usage.m_days ? ":: " + root.usage.m_days + "d" : "" }

          Repeater {
            model: root.models
            delegate: StatRow {
              required property var modelData
              label: modelData.name
              upper: false
              value: modelData.tokens
              note: modelData.cost
            }
          }
        }

      }
    }
  }
}
