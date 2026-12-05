import QtQuick
import QtQuick.Shapes
import qs.Commons

Item {
  id: root

  property bool docked: false
  property color fillColor: Colors.panelFill
  property color strokeColor: Colors.edge
  property real strokeWidth: Style.surface.borderWidth
  property real chamfer: Style.shape.chamfer

  property real neck: docked ? Style.shape.neck : 0
  readonly property real sideInset: neck

  readonly property real _h: strokeWidth / 2
  readonly property real _l: neck + _h
  readonly property real _r: width - neck - _h
  readonly property real _t: _h
  readonly property real _b: height - _h
  readonly property real cut: Math.max(0, Math.min(chamfer, (_r - _l) / 2, (_b - _t) / 2))
  readonly property int cutCorner: docked ? Qt.BottomRightCorner : Qt.TopRightCorner
  readonly property real _n: neck + _h

  // the paths overlap, so a faded shape is flattened first or its overlaps show; at full opacity drawing them
  // one over the other gives the same pixels without the offscreen texture. the walk binds to every opacity and
  // parent up the tree
  readonly property bool faded: {
    for (let p = root; p; p = p.parent) if (p.opacity < 1) return true
    return false
  }

  layer.enabled: faded && width > 0 && height > 0
  layer.smooth: true

  Shape {
    anchors.fill: parent
    visible: root.width > 0 && root.height > 0
    preferredRendererType: Shape.CurveRenderer

    ShapePath {
      fillColor: root.docked ? "transparent" : root.fillColor
      strokeColor: root.docked ? "transparent" : root.strokeColor
      strokeWidth: root.docked ? 0 : root.strokeWidth
      joinStyle: ShapePath.MiterJoin
      startX: root._l; startY: root._t
      PathLine { x: root._r - root.cut; y: root._t }
      PathLine { x: root._r; y: root._t + root.cut }
      PathLine { x: root._r; y: root._b }
      PathLine { x: root._l; y: root._b }
      PathLine { x: root._l; y: root._t }
    }

    ShapePath {
      fillColor: root.docked ? root.fillColor : "transparent"
      strokeColor: "transparent"
      strokeWidth: 0
      startX: 0; startY: 0
      PathLine { x: root.width; y: 0 }
      PathQuad { x: root._r; y: root._n; controlX: root._r; controlY: 0 }
      PathLine { x: root._r; y: root._b - root.cut }
      PathLine { x: root._r - root.cut; y: root._b }
      PathLine { x: root._l; y: root._b }
      PathLine { x: root._l; y: root._n }
      PathQuad { x: 0; y: 0; controlX: root._l; controlY: 0 }
    }

    ShapePath {
      fillColor: "transparent"
      strokeColor: root.docked ? root.strokeColor : "transparent"
      strokeWidth: root.docked ? root.strokeWidth : 0
      joinStyle: ShapePath.MiterJoin
      capStyle: ShapePath.FlatCap
      startX: root.width; startY: root._t
      PathQuad { x: root._r; y: root._n; controlX: root._r; controlY: root._t }
      PathLine { x: root._r; y: root._b - root.cut }
      PathLine { x: root._r - root.cut; y: root._b }
      PathLine { x: root._l; y: root._b }
      PathLine { x: root._l; y: root._n }
      PathQuad { x: 0; y: root._t; controlX: root._l; controlY: root._t }
    }
  }
}
