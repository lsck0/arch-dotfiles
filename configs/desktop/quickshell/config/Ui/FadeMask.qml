import QtQuick
import QtQuick.Effects

// masks the item itself: a fill painted over a translucent card shows as a box; threshold 0.5, spread 1 = smoothstep
MultiEffect {
  maskEnabled: true
  maskThresholdMin: 0.5
  maskSpreadAtMin: 1
}
