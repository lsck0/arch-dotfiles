// PanelWindow for a test shell under offscreen Qt, which has no layer-shell backend: a FloatingWindow taking the
// panel's own properties, imported after Quickshell so it shadows the real type.
import QtQuick
import Quickshell

FloatingWindow {
  component Edges: QtObject {
    property bool top
    property bool bottom
    property bool left
    property bool right
  }

  component Margins: QtObject {
    property int top
    property int bottom
    property int left
    property int right
  }

  property Edges anchors: Edges { }
  property Margins margins: Margins { }
  property int exclusiveZone
  property int exclusionMode
  property bool aboveWindows
  property bool focusable
}
