pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons

// its own layer surfaces blur the live screen; the overlay's card above takes the wallpaper blur
Variants {
  id: root

  property bool shown: false
  property real progress: 1
  property bool interactive: true
  // rises above the open overlay instead of replacing it: an auth prompt answers the overlay under it
  property bool stacked: false

  // a click outside the card, or another overlay opening
  signal dismissed()

  function overlayClaim() {
    if (root.stacked) return
    var previous = Overlays.scrim
    Overlays.scrim = root
    if (previous && previous !== root) previous.dismissed()
  }

  function overlayRelease() {
    if (Overlays.scrim === root) Overlays.scrim = null
  }

  onInteractiveChanged: interactive ? overlayClaim() : overlayRelease()
  Component.onCompleted: if (interactive) overlayClaim()
  Component.onDestruction: overlayRelease()

  model: Quickshell.screens

  PanelWindow {
    required property var modelData

    screen: modelData
    visible: root.shown
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "quickshell-scrim"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    Rectangle {
      anchors.fill: parent
      color: Colors.scrim
      opacity: root.progress
    }

    MouseArea {
      anchors.fill: parent
      enabled: root.interactive
      onClicked: root.dismissed()
    }
  }
}
