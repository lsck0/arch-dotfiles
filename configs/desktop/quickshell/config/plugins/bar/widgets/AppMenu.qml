import QtQuick
import Quickshell
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "app-menu"
  barPriority: 55

  implicitWidth: button.implicitWidth

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    hoverFill: true
    labelVisible: false
    hasVisualContent: true
    fixedWidth: Style.bar.iconSlot
    tooltipText: "Applications"
    onPressed: Quickshell.execDetached(Paths.ipcCall("appsearch", "toggle"))

    // the lsck0 mark: the dark variant on a light theme, the white one on a dark theme
    Image {
      anchors.centerIn: parent
      width: Style.bar.iconCanvas
      height: Style.bar.iconCanvas
      source: Qt.resolvedUrl("../../../assets/lsck0-logo-" + (Style.translucency.light ? "dark" : "white") + ".svg")
      sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
      sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
      fillMode: Image.PreserveAspectFit
      smooth: true
    }
  }
}
