import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Wayland
import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Ui
import "widgets"

PanelWindow {
  id: root

  screen: modelData
  required property var modelData

  property QtObject shellHost: null
  property string mainScreenName: ""

  readonly property bool isMainScreen: mainScreenName === ""
    || !modelData
    || String(modelData.name) === mainScreenName

  // link writes bar.json from the bar_* options in mod.nu
  property var layouts: ({})
  readonly property var layoutConfig: (isMainScreen ? layouts.bar : layouts.barSecondary) || ({})

  WatchedFile {
    path: Paths.shellDir + "/bar.json"
    blockLoading: true
    onLoaded: root.layouts = Util.parseObject(text())
  }

  anchors {
    top: true
    left: true
    right: true
  }

  exclusiveZone: Style.bar.sizeHorizontal
  WlrLayershell.namespace: "quickshell-bar"
  implicitHeight: Style.bar.sizeHorizontal
  color: "transparent"

  ScreenMoveRemap { id: screenGuard; window: root }

  // libobs asks the portal for an idle inhibit no backend here honours; the main bar is always mapped, so it holds it
  IdleInhibitor {
    enabled: root.isMainScreen && ObsProcess.outputActive
    window: root
  }
  visible: !screenGuard.remapping

  readonly property var hyprMonitor: modelData ? Hyprland.monitorFor(modelData) : null
  readonly property bool fullscreenBelow: !!hyprMonitor && !!hyprMonitor.activeWorkspace
    && hyprMonitor.activeWorkspace.hasFullscreen === true
  readonly property bool quiet: Power.saver || fullscreenBelow

  property string activePanel: ""
  // the HoverPanel on screen, open or still closing; the toasts and desktop widgets read its rect to hide under it
  property var activePanelWindow: null
  // the docked PopupCard on screen
  property var activePopup: null
  // a docked panel or popup grows out of the bar: the hairline stops for its width and runs on down its sides
  readonly property var dock: activePanelWindow ? activePanelWindow.screenRect : activePopup ? activePopup.dockRect : null
  property string pinnedPanel: ""
  property bool keyboardPanel: false
  property var panelNames: []

  function panelRegister(id) {
    console.assert(id !== "", "panelRegister: a panel without a name")
    console.assert(!id.includes(" "), "panelRegister: list joins the names by spaces", id)
    if (panelNames.indexOf(id) === -1) panelNames = panelNames.concat([id])
  }

  function panelUnregister(id) {
    console.assert(id !== "", "panelUnregister: a panel without a name")
    panelNames = panelNames.filter(function(name) { return name !== id })
    console.assert(panelNames.indexOf(id) === -1, "panelUnregister: the panel stays listed", id)
  }

  function panelShow(id, pinned, keyboard) {
    console.assert(id !== "", "panelShow: a panel without a name")
    console.assert(pinned || !keyboard, "panelShow: a panel shown by hover takes the keyboard", id)
    pinnedPanel = pinned ? id : ""
    keyboardPanel = keyboard
    // after the pin: letting one go makes its panel start the close timer (HoverPanel.held)
    hoverCloseTimer.stop()
    switchIntent.stop()
    console.assert(!hoverCloseTimer.running, "panelShow: the panel closes under its reader", id)
    if (activePanel === id) return
    panelSwitching = activePanel !== ""
    activePanel = id
    panelHovered = false
    if (panelSwitching) switchSettle.restart()
  }

  function panelHide() {
    pendingPanel = ""
    pinnedPanel = ""
    keyboardPanel = false
    activePanel = ""
    // last: letting the pin go makes its panel start the close timer (HoverPanel.held)
    hoverCloseTimer.stop()
    switchIntent.stop()
    console.assert(!switchIntent.running, "panelHide: the next panel is still due")
    console.assert(!hoverCloseTimer.running, "panelHide: a second close is due")
  }

  function togglePanel(id) {
    console.assert(id !== "", "togglePanel: a panel without a name")
    if (activePanel === id) panelHide()
    else panelShow(id, true, true)
    console.assert(activePanel === id || activePanel === "", "togglePanel: another panel is open", id, activePanel)
  }

  function closePanel(id) {
    console.assert(id !== "", "closePanel: a panel without a name")
    if (activePanel === id) panelHide()
    console.assert(activePanel !== id, "closePanel: the panel stays open", id)
  }

  function panelClick(id) {
    console.assert(id !== "", "panelClick: a panel without a name")
    if (panelNames.indexOf(id) === -1) return
    if (activePanel === id && pinnedPanel === id) panelHide()
    else panelShow(id, true, false)
    console.assert(activePanel === id || activePanel === "", "panelClick: another panel is open", id, activePanel)
  }

  property bool triggerHovered: false
  property bool panelHovered: false

  Timer {
    id: hoverCloseTimer
    interval: 350

    onTriggered: {
      if (root.pinnedPanel !== "") return
      if (!root.triggerHovered && !root.panelHovered) root.panelHide()
    }
  }

  property bool panelSwitching: false

  Timer {
    id: switchSettle
    interval: 0
    onTriggered: root.panelSwitching = false
  }

  readonly property int hoverOpenDelayMs: 140
  readonly property int hoverSwitchDelayMs: 70

  property string pendingPanel: ""

  Timer {
    id: switchIntent
    interval: root.hoverOpenDelayMs
    onTriggered: root.applyHoverOpen(root.pendingPanel)
  }

  function hoverOpen(id) {
    console.assert(id !== "", "hoverOpen: a panel without a name")
    if (root.pinnedPanel === id) {
      root.triggerHovered = true
      return
    }

    hoverCloseTimer.stop()
    root.pendingPanel = id

    if (root.activePanel === id) {
      switchIntent.stop()
      root.applyHoverOpen(id)
      return
    }

    switchIntent.interval = root.activePanel === "" ? root.hoverOpenDelayMs : root.hoverSwitchDelayMs
    switchIntent.restart()
    console.assert(root.pendingPanel === id, "hoverOpen: another panel waits to open", id, root.pendingPanel)
  }

  function applyHoverOpen(id) {
    console.assert(id !== "", "applyHoverOpen: no panel is due")
    if (root.pendingPanel !== id || root.pinnedPanel === id) return
    if (root.activePanel !== id) root.panelShow(id, false, false)
    root.triggerHovered = true
    console.assert(root.activePanel === id,
      "applyHoverOpen: the hovered panel is not the open one", id, root.activePanel)
  }

  function hoverTriggerExit(id) {
    console.assert(id !== "", "hoverTriggerExit: a panel without a name")
    if (root.pendingPanel === id) { switchIntent.stop(); root.pendingPanel = "" }
    console.assert(root.pendingPanel !== id, "hoverTriggerExit: opens after the pointer left", id)

    if (root.activePanel !== id) {
      // a sweep across another trigger stopped the close timer and never opened that panel: the open one still closes
      if (root.activePanel !== "" && root.pinnedPanel === "" && !root.triggerHovered && !root.panelHovered) hoverCloseTimer.restart()
      return
    }

    root.triggerHovered = false
    hoverCloseTimer.restart()
  }

  function hoverPanelEnter(id) {
    console.assert(id !== "", "hoverPanelEnter: a panel without a name")
    if (root.activePanel !== id) return
    root.panelHovered = true
    hoverCloseTimer.stop()
    console.assert(!hoverCloseTimer.running, "hoverPanelEnter: closes under the pointer", id)
  }

  function hoverPanelExit(id) {
    console.assert(id !== "", "hoverPanelExit: a panel without a name")
    if (root.activePanel !== id) return
    root.panelHovered = false
    hoverCloseTimer.restart()
    console.assert(hoverCloseTimer.running, "hoverPanelExit: stays open for ever", id)
  }

  readonly property string ipcScreenName: modelData ? String(modelData.name) : ""

  readonly property bool ownsGlobalIpcTarget: {
    if (ipcScreenName === "") return true
    if (mainScreenName !== "") return ipcScreenName === mainScreenName
    var screens = Quickshell.screens
    return screens.length === 0 || String(screens[0].name) === ipcScreenName
  }

  readonly property string ipcTarget: ownsGlobalIpcTarget ? "bar" : "bar-" + ipcScreenName

  function panelUnknown(panel) {
    console.assert(!panelNames.includes(panel), "panelUnknown: the bar has this panel", panel)
    console.assert(panelNames.every(name => name !== ""),
      "panelUnknown: a panel without a name is registered", panelNames)
    return "unknown panel " + panel + ", panels: " + panelNames.join(" ")
  }

  IpcHandler {
    target: root.ipcTarget

    function open(panel: string): string {
      if (root.panelNames.indexOf(panel) === -1) return root.panelUnknown(panel)
      root.panelShow(panel, true, true)
      console.assert(root.keyboardPanel, "open: the opened panel takes no keys", panel)
      console.assert(root.activePanel === panel, "open: another panel is open", panel, root.activePanel)
      return "ok"
    }

    function close(): string {
      root.panelHide()
      console.assert(root.pinnedPanel === "", "close: a panel stays pinned", root.pinnedPanel)
      console.assert(root.activePanel === "", "close: a panel stays open", root.activePanel)
      return "ok"
    }

    function toggle(panel: string): string {
      if (root.panelNames.indexOf(panel) === -1) return root.panelUnknown(panel)
      root.togglePanel(panel)
      console.assert(root.keyboardPanel === (root.activePanel !== ""),
        "toggle: only an open panel takes the keyboard", panel)
      console.assert(root.activePanel === panel || root.activePanel === "",
        "toggle: another panel is open", panel, root.activePanel)
      return "ok"
    }

    function state(): string {
      console.assert(root.pinnedPanel === "" || root.pinnedPanel === root.activePanel,
        "state: another panel is pinned", root.pinnedPanel)
      console.assert(!root.keyboardPanel || root.pinnedPanel !== "",
        "state: a panel with the keyboard is not pinned", root.activePanel)
      return root.activePanel
    }
    function list(): string {
      console.assert(root.panelNames.every(name => !name.includes(" ")), "list: a name reads as two", root.panelNames)
      console.assert(new Set(root.panelNames).size === root.panelNames.length,
        "list: a panel is listed twice", root.panelNames)
      return root.panelNames.join(" ")
    }
  }

  property int layoutRevision: 0

  property var tooltipItem: null
  property string tooltipNext: ""
  // the shown widget and text: they change only when the tooltip shows, and stay while it fades out
  property var tooltipAnchor: null
  property string tooltipText: ""
  property bool tooltipShown: false

  function placeTooltip() {
    console.assert(tooltipItem !== null, "placeTooltip: no widget to show it under", tooltipNext)
    console.assert(tooltipNext !== "", "placeTooltip: an empty tooltip")
    tooltipAnchor = tooltipItem
    tooltipText = tooltipNext
    tooltipShown = true
  }

  Timer {
    id: tooltipDelay
    interval: 400
    onTriggered: if (root.tooltipItem !== null) root.placeTooltip()
  }

  function showTooltip(item, text) {
    if (!text) return
    console.assert(!!item, "showTooltip: no widget to show it under", text)
    tooltipItem = item
    tooltipNext = text
    console.assert(tooltipItem === item, "showTooltip: a tooltip under another widget", text)
    if (tooltipShown) placeTooltip()
    else tooltipDelay.restart()
  }

  function hideTooltip(item) {
    console.assert(item !== undefined, "hideTooltip: no widget")
    if (tooltipItem === item) {
      tooltipDelay.stop()
      tooltipShown = false
      tooltipItem = null
      console.assert(!tooltipDelay.running, "hideTooltip: shows after the pointer left")
    }
  }

  Rectangle {
    anchors.fill: parent
    color: Colors.bar.background
  }

  // one section's widgets in a row; any move or resize bumps the bar's layoutRevision for the separators
  component SectionRow: RowLayout {
    id: sectionRow
    required property var bar
    property alias section: sectionWidgets.section
    property alias dropped: sectionWidgets.dropped
    readonly property alias widgets: sectionWidgets

    anchors.verticalCenter: parent.verticalCenter
    spacing: 0
    onXChanged: bar.layoutRevision++
    onWidthChanged: bar.layoutRevision++

    BarSection {
      id: sectionWidgets
      bar: sectionRow.bar
      section: ""
      spacing: Style.bar.itemGap
    }
  }

  component Hairline: Rectangle {
    anchors.bottom: parent.bottom
    height: Style.surface.borderWidth
    color: Colors.edge
    z: 1
  }
  Hairline { width: root.dock ? root.dock.x : root.width }
  Hairline { visible: root.dock !== null; x: root.dock ? root.dock.x + root.dock.width : 0; width: root.width - x }

  Scanlines { shown: !root.quiet }

  Item {
    id: rowArea
    anchors.fill: parent

    readonly property int keepClear: Style.bar.itemGap * 2
    readonly property int leftInset: Style.spacing.sm

    // one drop pass over all three sections: lowest barPriority first until the rows fit; ties go center, right, left
    readonly property var dropped: {
      const sections = [centerSection.widgets, rightSection.widgets, leftSection.widgets]
      var candidates = []
      var widths = [0, 0, 0]
      var counts = [0, 0, 0]

      for (let s = 0; s < sections.length; s++) {
        for (const widget of sections[s].candidates) {
          candidates.push({ section: s, index: widget.index, width: widget.width, priority: widget.priority, order: widget.order })
          widths[s] += widget.width
          counts[s]++
        }
      }

      candidates.sort(function(a, b) { return a.priority - b.priority || a.section - b.section || a.order - b.order })

      function rowWidth(s) {
        console.assert(s < sections.length, "rowWidth: no such section", s)
        console.assert(counts[s] >= 0, "rowWidth: more widgets dropped than the section holds", s, counts[s])
        return counts[s] === 0 ? 0 : widths[s] + (counts[s] - 1) * Style.bar.itemGap
      }
      function needed() {
        console.assert(rowArea.leftInset >= 0, "needed: the left section starts outside the bar", rowArea.leftInset)
        console.assert(counts[0] + counts[1] + counts[2] <= candidates.length,
          "needed: counts widgets that are not there", counts)
        return rowArea.leftInset + rowWidth(2) + rowArea.keepClear
          + (counts[0] > 0 ? rowWidth(0) + rowArea.keepClear : 0) + rowWidth(1)
      }

      var out = [{}, {}, {}]

      for (let i = 0; i < candidates.length && needed() > rowArea.width; i++) {
        const widget = candidates[i]
        out[widget.section][widget.index] = true
        widths[widget.section] -= widget.width
        counts[widget.section]--
      }

      return out
    }

    Item {
      id: leftHolder
      anchors.left: parent.left
      anchors.leftMargin: parent.leftInset
      anchors.verticalCenter: parent.verticalCenter
      height: parent.height
      clip: true
      width: Math.max(0, Math.min(leftSection.implicitWidth, parent.width - parent.keepClear))

      SectionRow {
        id: leftSection
        anchors.left: parent.left
        bar: root
        section: "left"
        dropped: rowArea.dropped[2]
      }
    }

    Item {
      id: rightHolder
      readonly property real room: Math.max(0, parent.width - leftHolder.x - leftHolder.width - parent.keepClear
        - (centerSection.implicitWidth > 0 ? centerSection.implicitWidth + parent.keepClear : 0))
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      height: parent.height
      clip: true
      width: Math.min(rightSection.implicitWidth, room)

      SectionRow {
        id: rightSection
        anchors.right: parent.right
        bar: root
        section: "right"
        dropped: rowArea.dropped[1]
      }
    }

    Item {
      id: centerHolder
      // both sections at their widest so far, so a workspace or tray icon coming or going leaves the centre in place
      property real leftWidest: 0
      property real rightWidest: 0
      readonly property real leftWidth: leftHolder.width
      readonly property real rightWidth: rightHolder.width
      readonly property real barWidth: parent.width
      onLeftWidthChanged: leftWidest = Math.max(leftWidest, leftWidth)
      onRightWidthChanged: rightWidest = Math.max(rightWidest, rightWidth)

      onBarWidthChanged: {
        leftWidest = leftWidth
        rightWidest = rightWidth
      }

      readonly property real gapLeftWidest: leftHolder.x + Math.max(leftWidth, leftWidest) + parent.keepClear
      readonly property real gapRightWidest: barWidth - Math.max(rightWidth, rightWidest) - parent.keepClear
      readonly property bool fitsWidest: gapRightWidest - gapLeftWidest >= centerSection.implicitWidth
      readonly property real gapLeft: fitsWidest ? gapLeftWidest : leftHolder.x + leftWidth + parent.keepClear
      readonly property real gapRight: fitsWidest ? gapRightWidest : rightHolder.x - parent.keepClear
      anchors.verticalCenter: parent.verticalCenter
      height: parent.height
      clip: true
      width: Math.max(0, Math.min(centerSection.implicitWidth, gapRight - gapLeft))
      // on the midpoint of the gap between the left and the right section
      x: gapLeft + Math.max(0, gapRight - gapLeft - width) / 2

      SectionRow {
        id: centerSection
        anchors.horizontalCenter: parent.horizontalCenter
        bar: root
        section: "center"
        dropped: rowArea.dropped[0]
      }
    }
  }

  PopupWindow {
    // mapped until the fade out ends
    visible: root.visible && root.tooltipAnchor !== null && (root.tooltipShown || tooltipSurface.opacity > 0)
    color: "transparent"
    implicitWidth: tooltipSurface.width
    implicitHeight: tooltipSurface.height
    anchor.window: root // qmllint disable missing-property
    anchor.rect.x: { // qmllint disable unqualified unresolved-type
      if (!root.tooltipAnchor) return 0
      var pos = root.tooltipAnchor.mapToItem(root.contentItem, 0, 0)
      return Math.max(0, Math.min(root.width - tooltipSurface.width, pos.x))
    }
    anchor.rect.y: Style.bar.sizeHorizontal + Style.spacing.xs

    BorderSurface {
      id: tooltipSurface
      color: Colors.tooltip.background
      borderSpec: Border.flat(Colors.tooltip.border, Style.normalBorderWidth)
      leftPadding: Style.spacing.controlPaddingX
      rightPadding: Style.spacing.controlPaddingX
      topPadding: Style.spacing.controlPaddingY
      bottomPadding: Style.spacing.controlPaddingY
      height: tooltipRow.implicitHeight + contentTopInset + contentBottomInset
      width: tooltipRow.implicitWidth + contentLeftInset + contentRightInset

      opacity: root.tooltipShown ? 1 : 0
      FadeBehavior on opacity {}
      transform: Translate {
        y: root.tooltipShown ? 0 : -Style.motion.travel
        FadeBehavior on y { entering: targetValue === 0 }
      }

      Row {
        id: tooltipRow
        x: tooltipSurface.contentLeftInset
        y: tooltipSurface.contentTopInset
        spacing: Style.spacing.xs

        Label {
          anchors.baseline: tooltipLabel.baseline
          text: ">"
          color: Colors.textDim
          caption: true
        }

        Label {
          id: tooltipLabel
          // tray items supply their own tooltip text, which can be any length
          width: Math.min(implicitWidth, Style.panelWidth.wide)
          wrapMode: Text.Wrap
          maximumLineCount: 3
          elide: Text.ElideRight
          text: root.tooltipText
          color: Colors.tooltip.text
          caption: true
        }
      }
    }
  }
}
