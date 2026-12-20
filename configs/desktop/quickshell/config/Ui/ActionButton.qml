import QtQuick
import qs.Commons

// one of a hover panel's action row, an equal share of its width
Button {
  property int columns: 3

  focusable: true
  variant: "action"
  width: (parent.width - Style.spacing.xs * (columns - 1)) / columns
}
