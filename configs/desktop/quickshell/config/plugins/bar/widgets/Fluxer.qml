import qs.Commons

// Fluxer's voice call as Discord.qml shows Discord's, from fluxer-voice.nu; Fluxer takes no commands, so no buttons
Discord {
  moduleName: "fluxer"
  statePath: Paths.runtimeDir + "/quickshell-fluxer-voice.json"
  controllable: false
}
