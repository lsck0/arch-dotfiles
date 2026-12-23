pragma Singleton
import QtQuick

// the one overlay open: a newly opened one dismisses it; a stacked one (the polkit prompt) never claims the place and
// stays above it. ScrimLayer dims the screen behind them all.
QtObject {
  id: root

  property var scrim: null
  // the Scrim of every overlay on screen, fading ones too, newest last
  property var shown: []
  readonly property real progress: shown.reduce((most, scrim) => Math.max(most, scrim.progress), 0)

  function add(scrim) { if (!shown.includes(scrim)) shown = shown.concat([scrim]) }
  function remove(scrim) { if (shown.includes(scrim)) shown = shown.filter(s => s !== scrim) }

  function dismiss() {
    const top = shown.findLast(scrim => scrim.interactive)
    if (top) top.dismissed()
  }
}
