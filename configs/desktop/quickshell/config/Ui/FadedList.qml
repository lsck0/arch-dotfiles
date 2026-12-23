pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import qs.Commons

// an overlay's list: it stops at its ends, keeps its bar beside it and, while it overflows, its last row fades
ListView {
  id: fadedList

  // what a page key steps by, for a list the keyboard cursor walks
  property alias rowHeight: listCursor.rowHeight
  readonly property ListCursor cursor: ListCursor { id: listCursor; list: fadedList }
  // the room to leave on the right for the bar
  readonly property int gutter: scrollBar.gutter
  readonly property ListFade fade: ListFade { parent: fadedList.parent; list: fadedList }

  clip: true
  spacing: Style.spacing.xs
  boundsBehavior: Flickable.StopAtBounds
  ScrollBar.vertical: ListScrollBar { id: scrollBar; list: fadedList }
  layer.enabled: fade.overflows
  layer.effect: FadeMask { maskSource: fadedList.fade }
}
