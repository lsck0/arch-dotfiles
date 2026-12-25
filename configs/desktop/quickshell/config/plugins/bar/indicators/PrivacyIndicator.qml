import QtQuick
import Quickshell.Services.Pipewire
import qs.Commons
import qs.Ui

// lit while a stream reads one of its devices, naming the apps that read
BarIndicator {
  id: root

  // rejected before their properties are read: the tracker binds reader streams, reading theirs here would loop
  readonly property var videoSources: Audio.nodes.filter(n => !n.isStream
    && (n.type & PwNodeType.VideoSource) === PwNodeType.VideoSource)

  // xdph's screencast node, a Video/Source to Pipewire; since 1.5 named after the portal, media.name xdph-streaming-<n>
  readonly property string screencastPrefix: "xdph-streaming-"
  readonly property string screencastNode: "xdg-desktop-portal-hyprland"

  function isScreencast(n) {
    console.assert(!!n, "isScreencast: no node")
    console.assert(screencastPrefix !== "", "isScreencast: every node starts with an empty prefix")
    return n.name === screencastNode || (n.properties?.["media.name"] ?? "").startsWith(screencastPrefix)
  }

  property string label: ""
  property var devices: []

  readonly property var readers: {
    var out = []

    for (let i = 0; i < devices.length; i++) {
      let targets = Audio.targetsOf(devices[i])
      // an app's stream, not a filter chain the device feeds or the shell's own mic meter
      for (let j = 0; j < targets.length; j++)
        if (targets[j].isStream && !Audio.isPeakMonitor(targets[j]) && out.indexOf(targets[j]) < 0) out.push(targets[j])
    }

    return out
  }

  readonly property var readerNames: {
    var names = []

    for (let i = 0; i < readers.length; i++) {
      let name = Audio.appName(readers[i])
      if (names.indexOf(name) < 0) names.push(name)
    }

    return names
  }

  active: readers.length > 0
  foreground: Colors.capturing
  tooltipText: readerNames.length > 0 ? label + " :: " + readerNames.join(", ") : label

  PwObjectTracker { objects: root.readers }
}
