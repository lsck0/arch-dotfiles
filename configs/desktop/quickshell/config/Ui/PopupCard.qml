import QtQuick
import Quickshell
import Quickshell.Hyprland
import qs.Commons

PopupWindow {
  id: root

  required property Item anchorItem
  required property var bar
  property var owner: null
  property int margin: Style.gapsOut
  property int padding: Style.surface.padding
  property int contentWidth: Style.space(280)
  property int contentHeight: Style.space(200)
  property bool open: false

  readonly property bool docked: bar !== null
  readonly property real neckWidth: docked ? Style.shape.neck * 2 : 0

  readonly property var anchorWindow: anchorItem ? anchorItem.QsWindow.window : null
  readonly property var popupScreen: anchorWindow ? anchorWindow.screen : null
  readonly property real screenW: popupScreen ? popupScreen.width : 0
  readonly property real screenH: popupScreen ? popupScreen.height : 0
  readonly property real barH: anchorWindow ? anchorWindow.height : 0
  readonly property real availableCardWidth: screenW > 0
    ? Math.max(Style.space(120), screenW - root.margin * 2 - root.neckWidth)
    : 0
  readonly property real availableCardHeight: screenH > 0
    ? Math.max(Style.space(120), screenH - barH - root.margin * 2)
    : 0
  readonly property real verticalContentInset: (padding + Style.surface.borderWidth) * 2

  function fittedContentWidth(width, cap) {
    console.assert(cap === undefined || cap > 0, "fittedContentWidth: a cap of nothing", cap)
    var desired = Math.max(1, Number(width) || 1)
    var maxWidth = root.availableCardWidth > 0 ? root.availableCardWidth : desired
    if (cap !== undefined && Number(cap) > 0) maxWidth = Math.min(maxWidth, Number(cap))
    const fitted = Math.round(Math.min(desired, maxWidth))
    console.assert(fitted >= 1, "fittedContentWidth: no width for", width)
    return fitted
  }

  function fittedContentHeight(implicitHeight, cap) {
    console.assert(cap === undefined || cap > 0, "fittedContentHeight: a cap of nothing", cap)
    console.assert(!(implicitHeight < 0), "fittedContentHeight: a content less than nothing high", implicitHeight)
    var desired = Math.max(root.verticalContentInset, (Number(implicitHeight) || 0) + root.verticalContentInset)
    var maxHeight = root.availableCardHeight > 0 ? root.availableCardHeight : desired
    if (cap !== undefined && Number(cap) > 0) maxHeight = Math.min(maxHeight, Number(cap))
    const fitted = Math.round(Math.min(desired, maxHeight))
    console.assert(fitted > 0, "fittedContentHeight: no height for", implicitHeight)
    return fitted
  }

  function close() {
    console.assert(!owner || owner !== root, "close: closes itself through itself")
    console.assert(!owner || !("close" in owner) || typeof owner.close === "function",
      "close: its owner cannot close it")
    if (owner && "close" in owner) owner.close()
    else root.open = false
  }

  default property alias body: contentHolder.children

  // where it docks on the bar, which stops its hairline there
  readonly property rect dockRect: Qt.rect(anchor.rect.x, 0, implicitWidth, 0) // qmllint disable missing-property

  visible: open || boot.progress > 0
  onVisibleChanged: {
    if (!bar) return
    if (visible) bar.activePopup = root
    else if (bar.activePopup === root) bar.activePopup = null
  }
  color: "transparent"
  implicitWidth: contentWidth + neckWidth
  implicitHeight: contentHeight

  HyprlandFocusGrab {
    active: root.open
    windows: root.anchorWindow ? [root, root.anchorWindow] : [root]
    onCleared: root.close()
  }

  anchor {
    window: root.anchorWindow // qmllint disable missing-property
    adjustment: PopupAdjustment.Slide // qmllint disable missing-property
    edges: Edges.Top | Edges.Left // qmllint disable missing-property
    gravity: Edges.Bottom | Edges.Right // qmllint disable missing-property
    rect.width: 1 // qmllint disable unqualified unresolved-type
    rect.height: 1 // qmllint disable unqualified unresolved-type

    onAnchoring: { // qmllint disable unqualified
      if (!root.anchorItem || !root.bar) return

      var target = root.anchorItem
      var window = target.QsWindow.window
      if (!window) return
      var popupWidth = root.implicitWidth
      var point = window.contentItem.mapFromItem(target, target.width / 2 - popupWidth / 2, 0) // qmllint disable missing-property
      var rightmost = window.width - popupWidth - root.margin // qmllint disable missing-property
      root.anchor.rect.x = Math.round(Math.max(root.margin, Math.min(point.x, rightmost))) // qmllint disable missing-property
      root.anchor.rect.y = window.height // qmllint disable missing-property
    }
  }

  BootIn {
    id: boot
    active: root.open
    span: Math.min(card.width, card.height) / 2
  }

  function focusWalk(forward) {
    console.assert(typeof forward === "boolean", "focusWalk: forward is no boolean but", forward)
    var next = (keys.Window.activeFocusItem || keys).nextItemInFocusChain(forward)
    if (next) next.forceActiveFocus()
  }

  onOpenChanged: if (open) keys.forceActiveFocus()

  // Esc and q close, Tab and hjkl walk the focusable rows, like a HoverPanel
  PanelKeyCatcher {
    id: keys
    anchors.fill: parent
    blocked: !root.open
    onCloseRequested: root.close()
    onTextKey: function(text) { if (text === "q") root.close() }
    onTabRequested: function(direction) { root.focusWalk(direction > 0) }
    onMoveRequested: function(dx, dy) { root.focusWalk(dy > 0 || dx > 0) }

    // it fades in moving down out of the bar, and back up on the way out
    Item {
      id: reveal
      anchors.fill: parent
      opacity: boot.progress
      transform: Translate { y: -(1 - boot.progress) * Style.motion.travel }

      GlassCard {
        id: card
        width: root.width
        height: root.height
        docked: root.docked
        bracketInset: boot.bracketInset
        scanlines: root.open

        Item {
          id: contentHolder
          x: card.shape.sideInset + card.shape.strokeWidth + root.padding
          y: card.shape.strokeWidth + root.padding
          width: card.width - x * 2
          height: card.height - (card.shape.strokeWidth + root.padding) * 2
          opacity: boot.rowOpacity(1)
        }
      }
    }
  }
}
