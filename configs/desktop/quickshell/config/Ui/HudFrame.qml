pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Shapes
import qs.Commons

// corner marks that trace the rounded corners of what they frame, a short arm running on along each edge
Item {
  id: root
  anchors.fill: parent
  anchors.margins: margin + inset
  visible: shown && Style.fx.brackets
  z: 5

  property bool shown: true
  property color color: Colors.accent
  property int len: Style.fx.bracketLen
  readonly property int thick: Style.fx.bracketWidth
  property real strength: Style.emphasis.dim
  property real margin: 0
  property real inset: 0
  // the framed item's corner radius, so a mark sits concentric inside it
  property real radius: (parent as Rectangle)?.radius ?? Style.shape.data
  property bool topArms: true

  readonly property real _ch: thick / 2
  readonly property real _rc: Math.max(0, Math.min(radius - margin - inset - _ch, width / 2 - _ch, height / 2 - _ch))
  readonly property real _hlen: Math.max(0, Math.min(len, width / 2 - _rc - thick))
  readonly property real _vlen: Math.max(0, Math.min(len, height / 2 - _rc - thick))
  readonly property real _x0: _ch
  readonly property real _x1: width - _ch
  readonly property real _y0: _ch
  readonly property real _y1: height - _ch

  // one corner: (sx, sy) is the corner point, a step of 1 or -1 the direction its arms run in
  component Mark: ShapePath {
    id: mark
    required property real sx
    required property real sy
    required property int dx
    required property int dy
    fillColor: "transparent"
    strokeColor: root.color
    strokeWidth: root.thick
    capStyle: ShapePath.RoundCap
    joinStyle: ShapePath.RoundJoin
    startX: mark.sx + mark.dx * (root._rc + root._hlen); startY: mark.sy
    PathLine { x: mark.sx + mark.dx * root._rc; y: mark.sy }
    PathArc {
      x: mark.sx; y: mark.sy + mark.dy * root._rc
      radiusX: root._rc; radiusY: root._rc
      direction: mark.dx * mark.dy > 0 ? PathArc.Counterclockwise : PathArc.Clockwise
    }
    PathLine { x: mark.sx; y: mark.sy + mark.dy * (root._rc + root._vlen) }
  }

  Shape {
    anchors.fill: parent
    opacity: root.strength
    preferredRendererType: Shape.CurveRenderer

    Mark { sx: root._x0; sy: root._y1; dx: 1; dy: -1 }
    Mark { sx: root._x1; sy: root._y1; dx: -1; dy: -1 }
    Mark { sx: root._x0; sy: root._y0; dx: 1; dy: 1; strokeColor: root.topArms ? root.color : "transparent" }
    Mark { sx: root._x1; sy: root._y0; dx: -1; dy: 1; strokeColor: root.topArms ? root.color : "transparent" }
  }
}
