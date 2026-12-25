pragma Singleton
import Quickshell
import Quickshell.Io

Singleton {
  id: root

  signal changed(string script)

  IpcHandler {
    target: "toggles"

    function changed(script: string): string {
      console.assert(script !== "", "changed: no script named")
      console.assert(!script.includes("/"), "changed: takes a script's file name, not", script)
      root.changed(script)
      return "ok"
    }
  }
}
