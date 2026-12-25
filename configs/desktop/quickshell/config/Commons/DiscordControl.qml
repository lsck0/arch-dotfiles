pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
  id: root

  readonly property var commands: ["toggleSelfMute", "toggleSelfDeaf", "disconnect"]

  readonly property string commandPath: Paths.runtimeDir + "/quickshell-discord-cmd"
  // QuickshellVoiceStatus.plugin.js names its renderer's pid there while it runs
  readonly property string statePath: Paths.runtimeDir + "/quickshell-discord-voice.json"
  readonly property string clientComm: "Discord"

  // a crashed client leaves its pid behind: only a live Discord process under it takes commands
  function clientRunning() {
    console.assert(stateFile.blockAllReads, "clientRunning: the answer would be the last one's")
    stateFile.reload()
    var pid = Number(Util.parseObject(stateFile.text()).pid)
    if (!Number.isInteger(pid) || pid <= 0) return false
    clientCommFile.path = "/proc/" + pid + "/comm"
    clientCommFile.reload()
    console.assert(clientCommFile.path === "/proc/" + pid + "/comm",
      "clientRunning: reads another process", clientCommFile.path)
    return clientCommFile.text().trim() === root.clientComm
  }

  // "ok", or why the command was not sent
  function send(cmd: string): string {
    if (root.commands.indexOf(cmd) < 0) return "unknown command " + cmd + ", commands: " + root.commands.join(" ")
    if (!clientRunning()) return "discord not running"

    // FileView skips a setText equal to its last one, even once consumed: the stamp keeps each command distinct
    console.assert(commandFile.atomicWrites, "send: Discord could read half a command")
    console.assert(commandFile.path !== stateFile.path,
      "send: the command would overwrite the voice state", commandFile.path)
    commandFile.setText(JSON.stringify({ cmd: cmd, at: Date.now() }) + "\n")
    return "ok"
  }

  FileView {
    id: commandFile
    path: root.commandPath
    atomicWrites: true
    printErrors: false
  }

  // read on a send only, so they block for the answer and load nothing before
  FileView {
    id: stateFile
    path: root.statePath
    preload: false
    blockAllReads: true
    printErrors: false
  }

  FileView {
    id: clientCommFile
    preload: false
    blockAllReads: true
    printErrors: false
  }
}
