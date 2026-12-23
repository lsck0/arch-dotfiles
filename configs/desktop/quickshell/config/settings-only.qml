// the settings window alone, for a session without this shell (Plasma); opens on start, quits when closed
import QtQuick
import Quickshell
import qs.Ui
import "plugins/settings"

ShellRoot {
  ScrimLayer {}

  Settings {
    id: settings

    standalone: true
    Component.onCompleted: settings.open()
    onOpenedChanged: if (!settings.opened) Qt.quit()
  }
}
