pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import QtQuick.Effects
import qs.Commons
import qs.Ui
import "Quotes.js" as Quotes

Item {
  id: root
  property string mainScreenName: ""
  property var shellHost: null
  readonly property int taskMax: 12
  readonly property int reminderMax: 4
  readonly property int cardWidth: Style.space(520)
  readonly property var reminderRows: (TimerState.reminders || []).slice(0, root.reminderMax)
  readonly property var tasks: Array.prototype.slice.call(TaskState.tasks, 0, root.taskMax)
  readonly property int eventMax: 8
  readonly property var allDayAll: CalendarState.events.filter(e => e.allDay)
  readonly property var meetingsAll: CalendarState.events.filter(e => !e.allDay)
  readonly property var allDay: root.allDayAll.slice(0, root.eventMax)
  readonly property var meetings: root.meetingsAll.slice(0, root.eventMax)
  readonly property bool nowShown: TaskState.activeTask !== null || reminderRows.length > 0
  readonly property bool agendaEmpty: !nowShown && tasks.length === 0 && allDay.length === 0 && meetings.length === 0
  // narrower than this, the quote wraps a word per line: it is left out instead
  readonly property int quoteMinWidth: Style.space(240)
  readonly property int quoteWidth: Style.space(560)
  readonly property real notesShareMax: 0.35
  readonly property int quoteMargin: Style.spacing.lg * 3
  // desktop_quotes_file: the person's own list, ~ for the home; unset, unreadable or empty, the built-in one
  readonly property string quotesPath: Prefs.desktopQuotesFile.replace(/^~(?=\/|$)/, Paths.home)
  property var customQuotes: []
  property var quote: Quotes.forDate(new Date(), customQuotes)

  // a wallpaper's own quote (wallpapers/quotes.json, read from the repo so edits show at once) beats the daily one
  property string wallpaper: ""
  property bool wallpaperChanging: false
  property var wallpaperQuotes: ({})
  readonly property var quoteShown: wallpaperQuotes[wallpaper.slice(wallpaper.lastIndexOf("/") + 1)] || quote

  WatchedFile {
    path: Paths.dotfiles + "/wallpapers/quotes.json"
    onLoaded: root.wallpaperQuotes = Util.parseObject(text())
  }

  WatchedFile {
    path: root.quotesPath

    onLoaded: {
      var parsed
      try {
        parsed = JSON.parse(text())
      } catch (e) {
        console.warn("desktop quotes: " + root.quotesPath + ": " + e)
        parsed = []
      }
      root.customQuotes = Quotes.fromList(parsed)
    }

    onLoadFailed: root.customQuotes = []
  }

  onQuotesPathChanged: if (quotesPath === "") customQuotes = []
  onCustomQuotesChanged: quote = Quotes.forDate(new Date(), customQuotes)

  // a minute's poll, unlike a timer aimed at midnight, holds across a suspend
  Timer {
    interval: 60000
    running: true
    repeat: true

    onTriggered: {
      const next = Quotes.forDate(new Date(), root.customQuotes)
      console.assert(!!next.text, "quote timer: a quote without its text", next.author)
      console.assert(typeof next.author === "string", "quote timer: the author would read undefined", next.text)
      if (next !== root.quote) root.quote = next
    }
  }

  Variants {
    model: Quickshell.screens

    PanelWindow {
      id: panel
      required property var modelData
      readonly property var bar: root.shellHost ? root.shellHost.barFor(modelData) : null
      // toasts draw above in the same corner (overlay layer); the widgets stay, hiding them per toast disrupts more
      readonly property bool widgetsHidden: panelOver(widgetColumn, false)
      readonly property bool panelOverQuote: panelOver(quoteCard, true)
      // the window spans its screen, so these are its size without reading the window: that size resets to a
      // placeholder while unmapped, and the fade below decides the mapping
      readonly property real screenWidth: modelData.width
      readonly property real screenHeight: modelData.height

      // the bar's open panel drops from the top, so it covers an item it overlaps sideways and reaches down to; the
      // item's place comes from its margins in the screen's corner, never from its x and y, which follow the window
      function panelOver(item, fromBottom) {
        var open = bar ? bar.activePanelWindow : null
        if (!open || !open.visible) return false
        var rect = open.screenRect
        console.assert(rect.width > 0, "panelOver: an open panel without a width", rect.width)
        console.assert(rect.height > 0, "panelOver: an open panel without a height", rect.height)
        var itemX = panel.screenWidth - item.anchors.rightMargin - item.width
        var itemY = fromBottom ? panel.screenHeight - item.anchors.bottomMargin - item.height : item.anchors.topMargin
        return rect.x < itemX + item.width && rect.x + rect.width > itemX && rect.y + rect.height > itemY
      }

      // under the xray blur, a layer with nothing drawn shows a shifted crop of the cached wallpaper blur; it unmaps.
      // Only wants and fades count, never .visible or sizes: unmapped, every item reads invisible, and mapping resets
      // the size to a placeholder first, so either test would keep it unmapped or loop on its own binding
      readonly property bool contentShown: widgetColumn.opacity > 0 || quoteCard.wanted && quoteCard.opacity > 0

      screen: modelData
      visible: String(modelData.name) === root.mainScreenName && contentShown
      color: "transparent"
      WlrLayershell.namespace: "quickshell-desktop-widgets"
      WlrLayershell.layer: WlrLayer.Bottom
      // only a click into the notes takes keys: Hyprland hands an on-demand layer the keyboard when it maps and when the
      // pointer crosses it, and with mouse_refocus off the terminal under the pointer does not get it back
      WlrLayershell.keyboardFocus: notesEdit.focus ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
      onVisibleChanged: if (!visible) notesEdit.focus = false
      exclusionMode: ExclusionMode.Ignore

      anchors {
        top: true
        right: true
        bottom: true
        left: true
      }

      // the click focuses at once, not at the next pointer move; one outside the notes ends it
      HyprlandFocusGrab {
        active: panel.visible && notesEdit.focus
        windows: [panel]
        onCleared: notesEdit.focus = false
      }

      ScreenMoveRemap {
        id: screenGuard
        window: panel
      }

      // on the wallpaper, not the theme: light outlined text in a wide dark halo stays readable on any wallpaper
      Column {
        id: quoteCard
        readonly property int measure: Math.min(root.quoteWidth, panel.screenWidth - root.quoteMargin * 2)
        // shown unless it does not fit; the window maps on this, sizes only count once mapped
        readonly property bool wanted: Prefs.desktopQuote && !screenGuard.remapping
        readonly property real topEdge: panel.screenHeight - anchors.bottomMargin - height

        anchors.bottom: parent.bottom
        anchors.right: parent.right
        anchors.bottomMargin: root.quoteMargin
        anchors.rightMargin: root.quoteMargin
        width: measure
        spacing: Style.spacing.sm
        visible: wanted && measure >= root.quoteMinWidth
          && (!widgetColumn.visible || widgetColumn.anchors.topMargin + widgetColumn.height < topEdge)
        opacity: panel.panelOverQuote || root.wallpaperChanging ? 0 : 1
        layer.enabled: true

        layer.effect: MultiEffect {
          shadowEnabled: true
          shadowColor: Colors.wallpaperShadow
          shadowOpacity: 1
          blurMax: 48
          shadowBlur: 1
          shadowScale: 1.04
          shadowHorizontalOffset: 0
          shadowVerticalOffset: 0
        }

        TextMetrics {
          id: quoteMetrics
          font: quoteText.font
          text: quoteText.text
        }

        Label {
          id: quoteText
          readonly property int lines: Math.max(1, Math.ceil(quoteMetrics.advanceWidth / quoteCard.measure))

          anchors.right: parent.right
          // even lines: each takes its share of the text plus room to break, so the last line is never one word
          width: Math.min(quoteCard.measure, Math.ceil(quoteMetrics.advanceWidth / lines) + font.pixelSize * 3)
          text: "\u201c" + root.quoteShown.text + "\u201d"
          wrapMode: Text.WordWrap
          horizontalAlignment: Text.AlignRight
          font.pixelSize: Style.font.title + 4
          lineHeight: 1.15
          font.weight: Font.Medium
          color: Colors.wallpaperText
          style: Text.Outline
          styleColor: Colors.wallpaperShadow
        }

        SectionTitle {
          width: quoteCard.measure
          first: true
          text: root.quoteShown.author + (root.quoteShown.cite ? " \u00b7 " + root.quoteShown.cite : "")
          color: Colors.wallpaperText
          style: Text.Outline
          styleColor: Colors.wallpaperShadow
          wrapMode: Text.WordWrap
          horizontalAlignment: Text.AlignRight
        }

        // gives way at exit when a panel or the wallpaper reveal covers it, comes back at base
        FadeBehavior on opacity {}
      }

      Column {
        id: widgetColumn
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.topMargin: Style.bar.sizeHorizontal + Style.spacing.lg
        anchors.rightMargin: Style.spacing.lg
        spacing: Style.spacing.md
        visible: Prefs.desktopAgenda && !screenGuard.remapping
        opacity: panel.widgetsHidden ? 0 : 1

        FadeBehavior on opacity {}

        Card {
          id: pomoCard
          heading: "Pomodoro"
          visible: TimerState.pomoRunning

          Item {
            width: parent.width
            implicitHeight: Math.max(phaseText.implicitHeight, clockText.implicitHeight)

            Label {
              id: phaseText
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              text: TimerState.pomoPhaseLabel + (TimerState.pomoPaused ? " :: paused" : "")
            }

            Label {
              id: clockText
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              text: Util.clock(TimerState.pomoRemainingSeconds)
              color: TimerState.pomo.phase === "work" ? Colors.accentText : Colors.okText
              font.pixelSize: Style.font.title
              font.bold: true
            }
          }

          Rectangle {
            width: parent.width
            height: Style.spacing.xs
            color: Style.selectedFill

            Rectangle {
              height: parent.height
              width: parent.width * (TimerState.pomoTotalSeconds > 0
                ? Math.max(0, Math.min(1, 1 - TimerState.pomoRemainingSeconds / TimerState.pomoTotalSeconds))
                : 0)
              color: TimerState.pomo.phase === "work" ? Colors.accent : Colors.ok
            }
          }
        }

        Card {
          id: agendaCard
          heading: "Agenda"
          visible: !root.agendaEmpty
          // a busy day on a short screen: the agenda gives way, so the notes card below stays on screen and clickable
          height: Math.max(0, Math.min(implicitHeight, panel.screenHeight - widgetColumn.anchors.topMargin - Style.spacing.lg
            - (pomoCard.visible ? pomoCard.height + widgetColumn.spacing : 0)
            - (notesCard.visible ? notesCard.height + widgetColumn.spacing : 0)))
          clip: true
          censored: ObsProcess.live || Prefs.desktopBlur
          onHeadingClicked: TaskState.panelOpen = true

          // one section per kind, each capped on its own and naming what the cap hid
          SectionTitle {
            text: "Now"
            visible: root.nowShown
            first: true
          }

          Line {
            visible: TaskState.activeTask !== null
            marker: "\u25b6"
            markerColor: Colors.accentText
            label: TaskState.activeTask ? TaskState.activeTask.desc : ""
            trailing: TaskState.activeElapsedText()
            trailingColor: Colors.accentText
          }

          Repeater {
            // keyed: the second tick near a due reminder rebuilds the list, never these delegates
            model: ScriptModel {
              values: root.reminderRows
              objectProp: "key"
            }

            delegate: Line {
              required property var modelData

              label: String(modelData.label || "")
              trailing: TimerState.remainingText(modelData.at - TimerState.nowSec)
              trailingColor: Colors.accent2Text
            }
          }

          More { hidden: TimerState.reminderCount - root.reminderMax }

          SectionTitle {
            text: "All day" + (CalendarState.stale ? " (offline)" : "")
            visible: root.allDay.length > 0
            first: !root.nowShown
          }

          Repeater {
            model: root.allDay

            delegate: Line {
              required property var modelData

              marker: modelData.marker
              markerColor: modelData.markerColor
              label: modelData.summary
              // "all day" is the section's name; only another day's date is left to say
              trailing: modelData.when.replace(/ ?all day$/, "")
              trailingColor: Colors.accent2Text
            }
          }

          More { hidden: root.allDayAll.length - root.eventMax }

          SectionTitle {
            text: "Meetings" + (CalendarState.stale ? " (offline)" : "")
            visible: root.meetings.length > 0
            first: !root.nowShown && root.allDay.length === 0
          }

          Repeater {
            model: root.meetings

            delegate: Line {
              required property var modelData

              marker: modelData.marker
              markerColor: modelData.markerColor
              label: modelData.summary
              trailing: modelData.when
              trailingColor: Colors.accentText
            }
          }

          More { hidden: root.meetingsAll.length - root.eventMax }

          SectionTitle {
            text: "To do"
            visible: root.tasks.length > 0
            first: !root.nowShown && root.allDay.length === 0 && root.meetings.length === 0
          }

          Repeater {
            model: root.tasks

            delegate: Line {
              required property var modelData

              readonly property bool ranked: modelData.priority === "H" || modelData.priority === "M"

              // overdue first, then the priority by its letter; L and none stay an empty box
              marker: modelData.overdue ? "!" : ranked ? modelData.priority : "\u25a1"
              markerColor: modelData.overdue ? Colors.urgentText
                : modelData.priority === "H" ? Colors.warnText : ranked ? Colors.foreground : Colors.textDim
              label: modelData.desc
              trailing: [modelData.scheduled, modelData.due].filter(t => t !== "").join("  ")
              trailingColor: modelData.overdue ? Colors.urgentText : Colors.textDim
            }
          }

          More { hidden: TaskState.tasks.length - root.taskMax }
        }

        Card {
          id: notesCard
          heading: "Notes"
          visible: NotesState.disk.trim().length > 0 || notesEdit.text.length > 0
          censored: ObsProcess.live || Prefs.desktopBlur

          Label {
            visible: NotesState.conflict
            text: "changed on disk"
            color: Colors.urgentText
            caption: true
          }

          KeyHints {
            width: parent.width
            visible: NotesState.conflict
            hints: [["CTRL+S", "overwrite disk"], ["CTRL+R", "take disk"]]
          }

          Flickable {
            id: notesView
            width: parent.width
            // a long note scrolls: the agenda above keeps its room
            height: Math.min(contentHeight, panel.screenHeight * root.notesShareMax)
            contentHeight: notesEdit.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            function cursorReveal(cursor) {
              console.assert(cursor.height > 0, "cursorReveal: a cursor without a height", cursor.height)
              console.assert(cursor.y >= 0, "cursorReveal: a cursor above the text", cursor.y)
              if (cursor.y < contentY) contentY = cursor.y
              else if (cursor.y + cursor.height > contentY + height) contentY = cursor.y + cursor.height - height
            }

            TextEdit {
              id: notesEdit
              width: notesView.width
              textFormat: TextEdit.PlainText
              color: Colors.foreground
              wrapMode: TextEdit.Wrap
              readOnly: ObsProcess.live
              selectByMouse: true
              persistentSelection: true
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              Component.onCompleted: text = NotesState.text
              onCursorRectangleChanged: if (activeFocus) notesView.cursorReveal(cursorRectangle)
              onTextChanged: if (activeFocus) NotesState.edit(text)
              onActiveFocusChanged: if (!activeFocus) NotesState.save()
              Keys.onEscapePressed: notesEdit.focus = false
              Keys.onPressed: function(event) {
                event.accepted = NotesState.conflictKey(event.key, event.modifiers)
              }
            }
          }

          Connections {
            target: NotesState
            function onTextChanged() { NotesState.syncInto(notesEdit) }
          }
        }
      }

      mask: Region {
        item: notesCard.visible && !panel.widgetsHidden ? notesCard : null

        Region {
          item: agendaCard.visible && !panel.widgetsHidden ? agendaCard.headingItem : null
        }
      }
    }
  }

  component Card: GlassCard {
    id: card
    property string heading: ""
    // streaming, recording or desktop_privacy_blur: the body blurs past reading, the heading stays so the card still shows
    property bool censored: false
    default property alias body: bodyCol.data
    readonly property alias headingItem: headingText

    signal headingClicked()

    width: root.cardWidth
    implicitHeight: inner.implicitHeight + Style.spacing.lg * 2

    Column {
      id: inner
      x: Style.spacing.lg
      y: Style.spacing.lg
      width: parent.width - Style.spacing.lg * 2
      spacing: Style.spacing.sm

      PanelSectionHeader {
        id: headingText
        text: card.heading

        MouseArea {
          anchors.fill: parent
          cursorShape: Qt.PointingHandCursor
          onClicked: card.headingClicked()
        }
      }

      Column {
        id: bodyCol
        width: parent.width
        spacing: Style.spacing.xs
        layer.enabled: card.censored

        layer.effect: MultiEffect {
          blurEnabled: true
          blur: 1
          blurMax: 64
        }
      }
    }
  }

  component SectionTitle: Label {
    property bool first: false

    width: parent ? parent.width : 0
    topPadding: first ? 0 : Style.spacing.sm
    caption: true
    dim: true
    font.capitalization: Font.AllUppercase
    font.letterSpacing: Style.labelTracking
  }

  component More: Label {
    property int hidden: 0

    visible: hidden > 0
    leftPadding: markerWidth.width + Style.spacing.sm
    text: "+" + hidden + " MORE"
    caption: true
    dim: true
  }

  // the marker column's width, so labels line up whatever glyph a row carries
  TextMetrics {
    id: markerWidth
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    text: "\u25b6"
  }

  component Line: Item {
    property string marker: ">"
    property color markerColor: Colors.textDim
    property string label: ""
    property string trailing: ""
    property color trailingColor: Colors.foreground

    width: parent ? parent.width : 0
    implicitHeight: Math.max(labelText.implicitHeight, trailingText.implicitHeight)

    Label {
      id: markerText
      anchors.left: parent.left
      anchors.baseline: labelText.baseline
      width: markerWidth.width
      horizontalAlignment: Text.AlignHCenter
      text: parent.marker
      color: parent.markerColor
    }

    // a long title wraps onto a second line instead of losing its end; the time stays on the first line
    Label {
      id: labelText
      anchors.left: markerText.right
      anchors.leftMargin: Style.spacing.sm
      anchors.right: trailingText.left
      anchors.rightMargin: Style.spacing.sm
      anchors.top: parent.top
      text: parent.label
      wrapMode: Text.WordWrap
      maximumLineCount: 2
      elide: Text.ElideRight
    }

    Label {
      id: trailingText
      anchors.right: parent.right
      anchors.baseline: labelText.baseline
      text: parent.trailing
      color: parent.trailingColor
    }
  }
}
