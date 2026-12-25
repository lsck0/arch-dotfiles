import QtQuick
import qs.Commons

// an overlay's share in the one scrim (ScrimLayer): how far it dims the screen, and its place as the one overlay open
Item {
  id: root

  property bool shown: false
  property real progress: 1
  property bool interactive: true
  // rises above the open overlay instead of replacing it: an auth prompt answers the overlay under it
  property bool stacked: false
  // the overlay is open; follows interactive, but only once switching is settled
  property bool claimed: false
  // replaced another overlay or was replaced by one: both then fade at the switch rate
  property bool switching: false

  // a click outside the card, or another overlay opening
  signal dismissed()

  function overlayClaim() {
    const previous = root.stacked ? null : Overlays.scrim
    root.switching = previous !== null && previous !== root
    // before the dismissal, so the scrim never runs empty between the two
    Overlays.add(root)
    if (!root.stacked) Overlays.scrim = root
    root.claimed = true
    console.assert(Overlays.shown.includes(root), "overlayClaim: the open overlay dims nothing")
    console.assert(root.stacked || Overlays.scrim === root,
      "overlayClaim: claimed, yet another overlay is the open one")
    if (!root.switching) return
    previous.switching = true
    previous.dismissed()
  }

  function overlayRelease() {
    if (root.stacked || Overlays.scrim === root) root.switching = false
    if (Overlays.scrim === root) Overlays.scrim = null
    root.claimed = false
    console.assert(!root.claimed, "overlayRelease: the release itself claimed")
    console.assert(Overlays.scrim !== root, "overlayRelease: released, yet still the open one")
  }

  onInteractiveChanged: interactive ? overlayClaim() : overlayRelease()
  onShownChanged: shown ? Overlays.add(root) : Overlays.remove(root)
  Component.onCompleted: {
    if (shown) Overlays.add(root)
    if (interactive) overlayClaim()
  }
  Component.onDestruction: {
    overlayRelease()
    Overlays.remove(root)
  }
}
