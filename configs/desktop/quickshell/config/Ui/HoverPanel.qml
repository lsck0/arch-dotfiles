import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import qs.Commons

PanelWindow {
  id: root

  // the widget it hangs off gives the bar and the panel's name
  property var bar: anchorWidget ? anchorWidget.bar : null
  property string moduleName: anchorWidget ? anchorWidget.moduleName : ""
  property real padding: Style.surface.padding
  property string title: ""
  // the brackets, title and scroll track; a panel with its own accent (the media panel's cover colour) sets both
  property color accent: Colors.accent
  property color accentText: Colors.accentText
  readonly property real titleInset: titleBar.visible ? titleBar.height + Style.spacing.sm : 0
  // made on the first open and dropped bodyReleaseMs after the last close, so a closed panel holds no items
  default property Component body
  property int bodyReleaseMs: 60000
  property bool bodyKept: false

  property BarWidget anchorWidget: null
  readonly property bool anchored: anchorWidget !== null

  readonly property real fadeHeight: Style.space(32)
  readonly property real gutter: Style.spacing.md

  // everything around the body: padding, the title and the card's bottom stroke, which the body must not run under
  readonly property real chromeHeight: padding * 2 + titleInset + card.shape.strokeWidth
  readonly property real screenBodyHeight: Math.max(Style.space(120),
    (screen ? screen.height : Style.space(1080)) - Style.bar.sizeHorizontal - Style.gapsOut * 2 - chromeHeight) // qmllint disable missing-property
  // a panel caps its body below the screen's room here; past it the body scrolls
  property real maxBodyHeight: screenBodyHeight
  readonly property real maxHeight: Math.min(maxBodyHeight, screenBodyHeight) + chromeHeight

  readonly property real bodyHeight: bodyLoader.item && bodyLoader.item.visible ? bodyLoader.item.implicitHeight : 0
  readonly property real targetHeight: Math.min(maxHeight, bodyHeight + chromeHeight)
  // the body's span on screen, in the body's own coordinates: a reading past it is scrolled away
  readonly property real viewTop: inner.contentY
  readonly property real viewBottom: inner.contentY + inner.height

  // the card glides to a new body height; the window resizes once, at once to grow and after the glide to shrink
  property real cardHeight: targetHeight
  property real heldHeight: 0
  Behavior on cardHeight {
    enabled: root.shown && bootIn.progress >= 1
    NumberAnimation {
      duration: Style.motion.base
      easing.type: Easing.BezierSpline
      easing.bezierCurve: Style.motion.enter
      onRunningChanged: root.heldHeight = running ? Math.max(root.heldHeight, root.cardHeight) : 0
    }
  }
  implicitHeight: Math.max(targetHeight, heldHeight)

  readonly property real anchoredLeft: {
    if (!anchored || !bar) return 0
    var centre = anchorWidget.barX + anchorWidget.width / 2
    return Math.max(0, Math.min(bar.width - implicitWidth, centre - implicitWidth / 2))
  }
  // where the panel sits on its screen: the toasts and the desktop widgets give way to it
  readonly property rect screenRect: Qt.rect(anchored ? anchoredLeft : (bar ? bar.width : 0) - implicitWidth,
    bar ? bar.exclusiveZone : 0, implicitWidth, cardHeight)

  signal opened()

  readonly property bool shown: bar !== null && bar.activePanel === moduleName
  readonly property bool keyboardOpened: shown && bar.keyboardPanel
  readonly property bool barPinned: shown && bar.pinnedPanel === moduleName

  // a hidden or dropped widget takes its panel off the bar: open, toggle and list refuse it, and an open one closes
  readonly property bool panelRegistered: bar !== null && moduleName !== "" && (!anchored || (anchorWidget.visible && !anchorWidget.dropped))
  onPanelRegisteredChanged: {
    if (panelRegistered) bar.panelRegister(moduleName)
    else if (bar) { bar.closePanel(moduleName); bar.panelUnregister(moduleName) }
  }
  Component.onCompleted: if (panelRegistered) bar.panelRegister(moduleName)
  Component.onDestruction: if (panelRegistered) bar.panelUnregister(moduleName)

  readonly property alias boot: bootIn

  visible: shown || bootIn.progress > 0
  onVisibleChanged: {
    if (visible) bodyRelease.stop()
    else bodyRelease.restart()
    if (!visible && bar && bar.activePanelWindow === root) bar.activePanelWindow = null
  }
  onShownChanged: {
    root.clicked = false

    if (!shown) return

    bodyKept = true
    bar.activePanelWindow = root
    inner.contentY = 0
    inner.contentX = -inner.leftMargin
    if (anchorWidget && anchorWidget.refreshBarX) anchorWidget.refreshBarX()

    keys.forceActiveFocus()
    opened()
  }

  readonly property bool windowActive: keys.Window.active
  onWindowActiveChanged: if (windowActive && keyboardOpened && keys.focus) walkFocus(true, false)
  onKeyboardOpenedChanged: if (windowActive && keyboardOpened && keys.focus) walkFocus(true, false)

  screen: bar && bar.screen ? bar.screen : null
  color: "transparent"

  anchors {
    top: true
    left: root.anchored
    right: !root.anchored
  }
  margins {
    top: 0 // qmllint disable missing-property
    left: root.anchored ? root.anchoredLeft : 0 // qmllint disable missing-property
    right: 0 // qmllint disable missing-property
  }

  WlrLayershell.namespace: "quickshell-panel-" + (moduleName || "panel")
  WlrLayershell.layer: WlrLayer.Overlay
  property bool pinned: false
  readonly property bool textFocused: {
    var f = keys.Window.activeFocusItem
    return !!f && "cursorPosition" in f && "selectByMouse" in f
  }
  readonly property bool held: pinned || barPinned || textFocused
  onHeldChanged: if (!held && !hover.hovered && bar) bar.hoverPanelExit(moduleName)
  // hovering never takes the keyboard from the window being typed in, only a click, a pin or opening it by key does
  WlrLayershell.keyboardFocus: !root.shown ? WlrKeyboardFocus.None
    : root.keyboardOpened ? WlrKeyboardFocus.Exclusive
    : root.held || root.clicked ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None

  property bool clicked: false

  Timer {
    id: bodyRelease
    interval: root.bodyReleaseMs
    onTriggered: root.bodyKept = false
  }

  HyprlandFocusGrab {
    active: root.shown && (root.held || root.clicked)
    windows: root.bar ? [root, root.bar] : [root]
    onCleared: if (root.bar) root.bar.closePanel(root.moduleName)
  }

  HoverHandler {
    id: hover
    onHoveredChanged: {
      if (!root.bar) return
      if (hovered) root.bar.hoverPanelEnter(root.moduleName)
      else if (!root.held) root.bar.hoverPanelExit(root.moduleName)
    }
  }

  // reveal scrolls the body until the item clears the edge fades; the first focus on open leaves the body at its top
  function focusItem(item, reveal) {
    console.assert(!!item, "focusItem: no item", root.moduleName)
    console.assert(item.forceActiveFocus !== undefined, "focusItem: takes an item, not", item)
    item.forceActiveFocus()
    if (reveal === false || !itemInside(item) || !inner.interactive) return
    var top = item.mapToItem(inner.contentItem, 0, 0).y
    if (top - fadeHeight < inner.contentY) scrollBy(top - fadeHeight - inner.contentY)
    else if (top + item.height + fadeHeight > inner.contentY + inner.height)
      scrollBy(top + item.height + fadeHeight - inner.contentY - inner.height)
  }

  function walkFocus(forward, reveal) {
    console.assert(typeof forward === "boolean", "walkFocus: forward is no boolean but", forward)
    var from = keys.Window.activeFocusItem || keys
    console.assert(from.nextItemInFocusChain !== undefined, "walkFocus: the focus lies on no item", from)
    var next = from.nextItemInFocusChain(forward)
    if (next && next !== from) focusItem(next, reveal)
  }

  readonly property real scrollStep: Style.space(48)

  function scrollBy(dy) {
    console.assert(isFinite(dy), "scrollBy: no distance", dy)
    inner.contentY = Math.max(0, Math.min(inner.contentHeight - inner.height, inner.contentY + dy))
    console.assert(inner.contentY <= Math.max(0, inner.contentHeight - inner.height),
      "scrollBy: scrolled past the end", inner.contentY)
    console.assert(inner.contentY >= 0, "scrollBy: scrolled above the top", inner.contentY)
  }

  function itemHidden(item, forward) {
    console.assert(itemInside(item), "itemHidden: asked of an item outside the body", root.moduleName)
    console.assert(typeof forward === "boolean", "itemHidden: forward is no boolean but", forward)
    var top = item.mapToItem(inner.contentItem, 0, 0).y
    return forward ? top + item.height > inner.contentY + inner.height : top < inner.contentY
  }

  // j/k past the view's edge, on a wrap or with nothing to focus scroll a step, so rows between controls stay readable
  function moveVertical(forward) {
    console.assert(typeof forward === "boolean", "moveVertical: forward is no boolean but", forward)
    console.assert(scrollStep > 0, "moveVertical: a step of nothing", scrollStep)
    var from = keys.Window.activeFocusItem || keys
    var next = from.nextItemInFocusChain(forward)

    var wraps = !next || next === from || !itemInside(next)
      || (itemInside(from) && (forward ? itemY(next) < itemY(from) : itemY(next) > itemY(from)))

    if ((wraps || itemHidden(next, forward)) && inner.interactive && !(forward ? inner.atYEnd : inner.atYBeginning))
      scrollBy((forward ? 1 : -1) * scrollStep)
    else walkFocus(forward)
  }

  readonly property int focusChainMax: 512

  function itemInside(item) {
    console.assert(item !== undefined, "itemInside: no item")
    for (let walk = item; walk; walk = walk.parent) if (walk === keys) return item !== keys
    return false
  }

  function itemY(item) {
    console.assert(!!item, "itemY: no item")
    const y = item.mapToItem(keys, 0, 0).y
    console.assert(isFinite(y), "itemY: an item without a place", y)
    return y
  }

  function focusChainItems() {
    let items = []
    let item = keys.nextItemInFocusChain(true)

    for (let step = 0; item && step < focusChainMax && items.indexOf(item) === -1; step++) {
      if (itemInside(item)) items.push(item)
      item = item.nextItemInFocusChain(true)
    }

    console.assert(items.length <= focusChainMax, "focusChainItems: past the walk's limit", items.length)
    console.assert(!items.includes(keys), "focusChainItems: the key catcher counts as a control")
    return items
  }

  function sectionHeaderYs(item, ys) {
    console.assert(Array.isArray(ys), "sectionHeaderYs: nowhere to collect to", ys)
    console.assert(item.children !== undefined, "sectionHeaderYs: no item", item)
    for (let i = 0; i < item.children.length; i++) {
      const child = item.children[i]
      if (!child.visible) continue
      if (child.panelSectionHeader === true) ys.push(itemY(child))
      else sectionHeaderYs(child, ys)
    }

    return ys
  }

  function sectionJump(forward) {
    console.assert(typeof forward === "boolean", "sectionJump: forward is no boolean but", forward)
    const headers = sectionHeaderYs(inner, []).sort(function(a, b) { return a - b })
    const items = focusChainItems()

    if (items.length === 0) return
    if (headers.length === 0) { walkFocus(forward); return }

    function sectionOf(y) {
      console.assert(isFinite(y), "sectionOf: no place", y)
      let section = 0
      while (section < headers.length && headers[section] <= y) section++
      console.assert(section <= headers.length, "sectionOf: a section past the last", section)
      return section
    }

    const current = keys.Window.activeFocusItem
    if (!current || !itemInside(current)) { focusItem(items[forward ? 0 : items.length - 1]); return }

    const sectionCount = headers.length + 1
    const from = sectionOf(itemY(current))
    console.assert(from < sectionCount, "sectionJump: the focus lies in no section", from, sectionCount)

    for (let step = 1; step <= sectionCount; step++) {
      const target = (from + (forward ? step : sectionCount - step)) % sectionCount
      for (let i = 0; i < items.length; i++) {
        if (sectionOf(itemY(items[i])) !== target) continue
        focusItem(items[i])
        return
      }
    }
    console.assert(false, "sectionJump: no section holds a control", root.moduleName, sectionCount)
  }

  BootIn {
    id: bootIn
    active: root.shown
    instant: root.bar !== null && root.bar.panelSwitching
    title: root.title
    span: Math.min(card.width, card.height) / 2
  }

  PanelKeyCatcher {
    id: keys
    anchors.fill: parent
    blocked: !root.shown
    onCloseRequested: if (root.bar) root.bar.closePanel(root.moduleName)
    onTextKey: function(text) { if (text === "q" && root.bar) root.bar.closePanel(root.moduleName) }
    onTabRequested: function(direction) { root.sectionJump(direction > 0) }
    onMoveRequested: function(dx, dy) {
      if (dy !== 0) root.moveVertical(dy > 0)
      else root.walkFocus(dx > 0)
    }
    onPageRequested: function(direction) { root.scrollBy(direction * (inner.height - root.scrollStep)) }

    Item {
      id: reveal
      width: parent.width
      height: Math.round(parent.height * bootIn.progress)
      clip: true
      opacity: bootIn.progress

      GlassCard {
        id: card
        width: root.width
        height: root.cardHeight
        docked: true
        bracketInset: bootIn.bracketInset
        bracketColor: root.accent
        scanlines: root.shown

        readonly property real contentLeftInset: shape.sideInset + shape.strokeWidth + root.padding
        readonly property real contentBottomInset: shape.strokeWidth + root.padding

        // the gutter keeps a row's focus cursor and fill, drawn past its edges, inside the clip
        Flickable {
          id: inner
          x: card.contentLeftInset - root.gutter
          y: root.padding + root.titleInset
          width: card.width - card.contentLeftInset * 2 + root.gutter * 2
          height: card.height - root.padding - card.contentBottomInset - root.titleInset
          opacity: bootIn.rowOpacity(1)
          leftMargin: root.gutter
          rightMargin: root.gutter
          contentWidth: width - root.gutter * 2
          contentHeight: Math.max(height, root.bodyHeight)
          interactive: root.bodyHeight > root.targetHeight - root.chromeHeight
          flickableDirection: Flickable.VerticalFlick
          boundsBehavior: Flickable.StopAtBounds
          clip: interactive || root.cardHeight !== root.targetHeight
          layer.enabled: interactive
          layer.effect: FadeMask { maskSource: bodyFade }
          Component.onCompleted: contentX = -leftMargin

          Loader {
            id: bodyLoader
            width: inner.contentWidth
            active: root.shown || root.bodyKept
            sourceComponent: root.body
          }
        }

        // more above or below: the body fades out at that edge and the scroll track shows where the view sits
        FadeRamp {
          id: bodyFade
          x: inner.x
          y: inner.y
          width: inner.width
          height: inner.height
          reach: root.fadeHeight
          fadeTop: inner.atYBeginning ? 0 : 1
          fadeBottom: inner.atYEnd ? 0 : 1
          layer.enabled: inner.interactive
        }

        Rectangle {
          id: scrollTrack
          visible: inner.interactive
          x: inner.x + inner.width - root.gutter + (root.padding - width) / 2
          y: inner.y
          width: Math.max(1, Style.space(3))
          height: inner.height
          color: Util.alpha(root.accent, Style.emphasis.disabled)
          opacity: inner.opacity

          Rectangle {
            y: inner.visibleArea.yPosition * scrollTrack.height
            width: parent.width
            height: Math.max(parent.width * 4, inner.visibleArea.heightRatio * scrollTrack.height)
            color: root.accent
          }
        }

        HudTitle {
          id: titleBar
          visible: root.title.length > 0
          z: 4
          x: card.contentLeftInset
          y: root.padding
          width: card.width - card.contentLeftInset * 2
          height: visible ? implicitHeight : 0
          text: root.title
          color: root.accentText
          // pinned by a click or opened from the keyboard: it stays when the pointer leaves
          suffix: root.barPinned ? ":: pinned" : ""
          typed: bootIn.typed
          // one step above the section headers, like an overlay card's title
          size: Style.font.title
          rule: true
          blinking: visible && root.shown
        }
      }
    }

    Item {
      anchors.fill: parent
      z: 1000
      PointHandler {
        acceptedButtons: Qt.AllButtons
        onActiveChanged: if (!active) root.clicked = true
      }
    }
  }
}
