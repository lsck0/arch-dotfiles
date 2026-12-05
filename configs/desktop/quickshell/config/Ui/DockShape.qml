import QtQuick
import QtQuick.Shapes
import qs.Commons

Item {
  id: root

  property bool docked: false
  property color fillColor: Colors.panelFill
  property color strokeColor: Colors.edge
  property real strokeWidth: Style.surface.borderWidth
  property real radius: Style.shape.surface

  property real neck: docked ? Style.shape.neck : 0
  readonly property real sideInset: neck

  readonly property real _h: strokeWidth / 2
  readonly property real _l: neck + _h
  readonly property real _r: width - neck - _h
  readonly property real _t: _h
  readonly property real _b: height - _h
  // every free corner is rounded by this, on the stroke's centre line; a docked card's top runs into the bar instead
  readonly property real corner: Math.max(0, Math.min(radius - _h, (_r - _l) / 2, (_b - _t) / 2))
  readonly property real _n: neck + _h

  layer.enabled: width > 0 && height > 0
  layer.smooth: true

  Shape {
    anchors.fill: parent
    visible: root.width > 0 && root.height > 0
    preferredRendererType: Shape.CurveRenderer

    ShapePath {
      fillColor: root.docked ? "transparent" : root.fillColor
      strokeColor: root.docked ? "transparent" : root.strokeColor
      strokeWidth: root.docked ? 0 : root.strokeWidth
      startX: root._l + root.corner; startY: root._t
      PathLine { x: root._r - root.corner; y: root._t }
      PathArc { x: root._r; y: root._t + root.corner; radiusX: root.corner; radiusY: root.corner }
      PathLine { x: root._r; y: root._b - root.corner }
      PathArc { x: root._r - root.corner; y: root._b; radiusX: root.corner; radiusY: root.corner }
      PathLine { x: root._l + root.corner; y: root._b }
      PathArc { x: root._l; y: root._b - root.corner; radiusX: root.corner; radiusY: root.corner }
      PathLine { x: root._l; y: root._t + root.corner }
      PathArc { x: root._l + root.corner; y: root._t; radiusX: root.corner; radiusY: root.corner }
    }

    ShapePath {
      fillColor: root.docked ? root.fillColor : "transparent"
      strokeColor: "transparent"
      strokeWidth: 0
      startX: 0; startY: 0
      PathLine { x: root.width; y: 0 }
      PathQuad { x: root._r; y: root._n; controlX: root._r; controlY: 0 }
      PathLine { x: root._r; y: root._b - root.corner }
      PathArc { x: root._r - root.corner; y: root._b; radiusX: root.corner; radiusY: root.corner }
      PathLine { x: root._l + root.corner; y: root._b }
      PathArc { x: root._l; y: root._b - root.corner; radiusX: root.corner; radiusY: root.corner }
      PathLine { x: root._l; y: root._n }
      PathQuad { x: 0; y: 0; controlX: root._l; controlY: 0 }
    }

    ShapePath {
      fillColor: "transparent"
      strokeColor: root.docked ? root.strokeColor : "transparent"
      strokeWidth: root.docked ? root.strokeWidth : 0
      capStyle: ShapePath.FlatCap
      startX: root.width; startY: root._t
      PathQuad { x: root._r; y: root._n; controlX: root._r; controlY: root._t }
      PathLine { x: root._r; y: root._b - root.corner }
      PathArc { x: root._r - root.corner; y: root._b; radiusX: root.corner; radiusY: root.corner }
      PathLine { x: root._l + root.corner; y: root._b }
      PathArc { x: root._l; y: root._b - root.corner; radiusX: root.corner; radiusY: root.corner }
      PathLine { x: root._l; y: root._n }
      PathQuad { x: 0; y: root._t; controlX: root._l; controlY: root._t }
    }
  }
}
