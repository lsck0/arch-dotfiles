pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons

// The one dim behind every overlay, one per shell root: an overlay replacing another takes it over as it is, so a
// switch neither brightens the screen nor dims it twice. Its own layer surfaces blur the live screen; the overlay's
// card above takes the wallpaper blur.
Variants {
  model: Quickshell.screens

  PanelWindow {
    required property var modelData

    screen: modelData
    visible: Overlays.shown.length > 0
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "quickshell-scrim"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    Rectangle {
      anchors.fill: parent
      color: Colors.scrim
      opacity: Overlays.progress
    }

    MouseArea {
      anchors.fill: parent
      onClicked: Overlays.dismiss()
    }
  }
}
