import QtQuick
import qs.Commons

// holds the cava process running while it exists
QtObject {
  Component.onCompleted: Cava.refCount++
  Component.onDestruction: Cava.refCount--
}
