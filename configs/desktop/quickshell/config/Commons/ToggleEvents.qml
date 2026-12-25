pragma Singleton
import Quickshell
import Quickshell.Io

Singleton {
  id: root

  signal changed(string script)

  IpcHandler {
    target: "toggles"

    function changed(script: string): string {
      root.changed(script)
      return "ok"
    }
  }
}
