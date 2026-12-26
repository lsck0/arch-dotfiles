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

  function add(scrim) {
    console.assert(!!scrim, "add: no scrim")
    console.assert(scrim.progress !== undefined, "add: no scrim but", scrim)
    if (!shown.includes(scrim)) shown = shown.concat([scrim])
    console.assert(shown.indexOf(scrim) === shown.lastIndexOf(scrim), "add: one overlay counts twice", scrim)
  }
  function remove(scrim) {
    console.assert(!!scrim, "remove: no scrim")
    if (shown.includes(scrim)) shown = shown.filter(s => s !== scrim)
    console.assert(!shown.includes(scrim), "remove: a closed overlay still counts", scrim)
  }

  function dismiss() {
    console.assert(shown.every(scrim => !!scrim), "dismiss: an overlay is gone without having been removed")
    // Qt's JS engine has no findLast
    const top = shown.filter(scrim => scrim.interactive).pop()
    if (top) top.dismissed()
  }
}
