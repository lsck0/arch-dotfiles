import QtQuick
import Quickshell.Services.Pipewire
import qs.Commons

// lit while an app records the mic, slashed and dim while it is muted; a click mutes or unmutes the default source
PrivacyIndicator {
  id: root

  readonly property var source: Pipewire.defaultAudioSource
  readonly property bool muted: !!source && !!source.audio && source.audio.muted

  label: muted ? "Microphone muted" : "Microphone"
  text: muted ? "\u{f036d}" : "\u{f036c}"
  foreground: muted ? Colors.textDim : Colors.capturing
  devices: Audio.sources
  // a muted mic shows even with no app reading it: the bar's one sign of the mute
  active: readers.length > 0 || muted
  tooltipText: (readerNames.length > 0 ? label + " :: " + readerNames.join(", ") : label) + (muted ? " :: click unmute" : " :: click mute")

  onPressed: function() { if (root.source && root.source.audio) root.source.audio.muted = !root.source.audio.muted }

  PwObjectTracker { objects: root.source ? [root.source] : [] }
}
