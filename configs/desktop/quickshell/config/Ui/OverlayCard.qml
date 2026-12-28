pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons

PanelWindow {
  id: root

  property bool open: false
  property string name: "overlay"
  property string title: ""
  property string suffix: ""
  property bool prompt: false
  property string query: ""
  property string placeholder: ""
  property color placeholderColor: Colors.textDim
  property var hints: []
  property real cardWidth: Style.space(560)
  property real cardHeight: Style.space(480)
  property bool scanlines: true
  property bool keyboard: true
  // never dismissed by another overlay and kept above one that opens after it (the polkit prompt)
  property bool stacked: false
  // a click outside the card leaves it open: a stray one must not answer for the user
  property bool modal: false
  property bool remapping: false

  signal dismissed()
  // every key while the key catcher has the focus, before any item under it: set event.accepted on the ones acted on
  signal keyPressed(var event)
  // shown again above a newer overlay with the key catcher focused: a card with a field takes the focus back from there
  signal restacked()

  function focusKeys() {
    console.assert(keyCatcher.enabled, "focusKeys: the key catcher takes no keys", root.name)
    keyCatcher.forceActiveFocus()
    console.assert(keyCatcher.focus, "focusKeys: another item keeps the focus", root.name)
  }

  default property alias content: body.data
  readonly property alias card: card
  readonly property alias boot: bootIn
  readonly property real contentWidth: body.width
  readonly property real contentHeight: body.height

  readonly property real inset: Style.surface.borderWidth + Style.surface.padding
  readonly property real promptHeight: Style.font.heading + Style.spacing.controlPaddingY * 2
  readonly property real chromeWidth: inset * 2
  readonly property real chromeHeight: inset * 2 + titleBar.implicitHeight + chrome.spacing
    + (root.prompt ? root.promptHeight + chrome.spacing : 0)
    + (root.hints.length > 0 ? footer.implicitHeight + chrome.spacing : 0)

  visible: (open || bootIn.progress > 0) && !remapping
  anchors { top: true; bottom: true; left: true; right: true }
  color: "transparent"
  exclusionMode: ExclusionMode.Ignore
  WlrLayershell.namespace: "quickshell-" + root.name
  WlrLayershell.layer: WlrLayer.Overlay
  WlrLayershell.keyboardFocus: root.open && root.keyboard ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

  // a layer surface stacks by creation: shown again, the card is created above the overlay that just claimed
  Connections {
    target: Overlays
    enabled: root.stacked && root.open
    function onScrimChanged() {
      if (!Overlays.scrim) return
      console.assert(Overlays.scrim !== scrim, "onScrimChanged: a stacked overlay took the open one's place", root.name)
      root.remapping = true
      console.assert(!root.visible, "onScrimChanged: stays mapped, so it never comes back above", root.name)
      Qt.callLater(() => { root.remapping = false; root.focusKeys(); root.restacked() })
    }
  }

  Item {
    id: keyCatcher
    focus: true
    Keys.priority: Keys.BeforeItem
    Keys.onPressed: function(event) { root.keyPressed(event) }
  }

  BootIn {
    id: bootIn
    active: scrim.claimed
    instant: scrim.switching
    title: root.title
    span: Math.min(card.width, card.height) / 2
  }

  // under this surface: outside the card it is clear, so the card alone takes the wallpaper blur
  Scrim {
    id: scrim
    shown: root.visible
    progress: bootIn.progress
    interactive: root.open
    stacked: root.stacked
    onDismissed: root.dismissed()
  }

  MouseArea {
    anchors.fill: parent
    enabled: root.open
    onClicked: if (!root.modal) root.dismissed()
  }

  GlassCard {
    id: card
    anchors.centerIn: parent
    width: Math.min(root.cardWidth, root.width - Style.gapsOut * 2)
    height: Math.min(root.cardHeight, root.height - Style.gapsOut * 2)
    opacity: bootIn.progress
    bracketInset: bootIn.bracketInset
    scanlines: root.scanlines

    MouseArea { anchors.fill: parent }

    Column {
      id: chrome
      x: root.inset
      y: root.inset
      width: card.width - root.inset * 2
      height: card.height - root.inset * 2
      spacing: Style.spacing.sm

      HudTitle {
        id: titleBar
        width: parent.width
        text: root.title
        suffix: root.suffix
        typed: bootIn.typed
        size: Style.font.title
        rule: true
        // a prompt line has its own caret: one cursor per card
        blinking: root.open && !root.prompt
      }

      PromptLine {
        id: promptLine
        visible: root.prompt
        width: parent.width
        height: root.promptHeight
        text: root.query
        placeholder: root.placeholder
        placeholderColor: root.placeholderColor
        running: root.open && root.prompt
      }

      Item {
        id: body
        width: parent.width
        height: Math.max(0, chrome.height - titleBar.height - chrome.spacing
          - (promptLine.visible ? promptLine.height + chrome.spacing : 0)
          - (footer.visible ? footer.height + chrome.spacing : 0))
      }

      KeyHints {
        id: footer
        width: parent.width
        visible: root.hints.length > 0
        hints: root.hints
        opacity: bootIn.rowOpacity(bootIn.staggerCap)
      }
    }
  }
}
