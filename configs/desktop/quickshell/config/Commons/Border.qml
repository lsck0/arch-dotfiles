pragma Singleton
import QtQuick

QtObject {
  function none() {
    const border = flat("transparent", 0)
    console.assert(border.width === 0, "none: no border, yet a width of", border.width)
    return border
  }

  function flat(color, width) {
    console.assert(Number(width) >= 0, "flat: a width below 0", width)
    console.assert(color !== undefined, "flat: no colour for a border of", width)
    var w = Number(width)
    return { color: color || "transparent", width: isFinite(w) && w > 0 ? w : 0 }
  }

  // a control's border in one of its states: normal, hover-cursor, focus or selected
  function controlSpec(state, foreground, accent) {
    console.assert(["normal", "hover-cursor", "focus", "selected"].includes(state), "controlSpec: no such state", state)
    console.assert(Style.focusBorderWidth > Style.normalBorderWidth,
      "controlSpec: the focus is no thicker than at rest", Style.focusBorderWidth)
    console.assert(Style.selectedBorderWidth > Style.normalBorderWidth,
      "controlSpec: a selection is no thicker than at rest", Style.selectedBorderWidth)
    var s = state === "focus" ? [Style.stateAccent(accent), Style.focusBorderAlpha, Style.focusBorderWidth]
      : state === "hover-cursor" ? [Style.stateForeground(foreground), Style.hoverBorderAlpha, Style.hoverBorderWidth]
      : state === "selected" ? [Style.stateAccent(accent), Style.selectedBorderAlpha, Style.selectedBorderWidth]
      : [Style.stateForeground(foreground), Style.normalBorderAlpha, Style.normalBorderWidth]
    const border = flat(Util.alpha(s[0], s[1]), s[2])
    console.assert(border.width > 0, "controlSpec: a control without a border when", state)
    return border
  }

  function width(spec) {
    console.assert(!spec || spec.width >= 0, "width: a width below 0", spec && spec.width)
    console.assert(!spec || typeof spec.width === "number", "width: no border spec", spec)
    return spec ? spec.width : 0
  }
  function color(spec) {
    console.assert(!spec || spec.color !== undefined, "color: no border spec", spec)
    return spec ? spec.color : "transparent"
  }
}
