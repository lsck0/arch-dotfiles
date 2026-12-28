import QtQuick
import QtQuick.Controls as Controls
import qs.Commons

Controls.TextField {
  id: root

  property color foreground: Colors.foreground
  property color accent: Colors.accent
  readonly property color selectionTint: Style.selectionFillFor(foreground, accent)
  property bool password: false
  // a password shown as typed; hidden again with its field, so a reopened one never starts readable
  property bool revealed: false
  property real horizontalPadding: Style.spacing.controlPaddingX
  property real verticalPadding: Style.spacing.inputPaddingY

  property bool hasCursor: false

  readonly property bool _focused: activeFocus
  readonly property bool _hot: hovered || hasCursor
  readonly property color _fill: Style.controlFill(_focused, _hot, foreground, accent)
  readonly property var _borderSpec: Border.controlSpec(_focused ? "focus" : (_hot ? "hover-cursor" : "normal"), root.foreground, root.accent)

  echoMode: password && !revealed ? TextInput.Password : TextInput.Normal
  onVisibleChanged: if (!visible) revealed = false
  font.family: Style.font.family
  font.pixelSize: Style.font.body
  color: foreground
  selectionColor: selectionTint
  selectedTextColor: Style.selectionTextFor(foreground, accent)
  placeholderTextColor: _focused || _hot ? Colors.textOnFill(Colors.textDim, _fill) : Colors.textDim

  Keys.onPressed: function (event) {
    if (root.readOnly || !Util.isWordDelete(event.key, event.modifiers)) return
    if (root.selectedText !== "") root.remove(root.selectionStart, root.selectionEnd)
    else root.remove(root.echoMode !== TextInput.Normal ? 0 : Util.wordStart(root.text, root.cursorPosition), root.cursorPosition)
    root.textEdited()
    event.accepted = true
  }

  leftPadding: horizontalPadding + Border.width(_borderSpec)
  rightPadding: horizontalPadding + Border.width(_borderSpec) + (password ? reveal.width : 0)
  topPadding: verticalPadding + Border.width(_borderSpec)
  bottomPadding: verticalPadding + Border.width(_borderSpec)

  Button {
    id: reveal
    visible: root.password
    anchors.right: parent.right
    anchors.rightMargin: Border.width(root._borderSpec)
    anchors.verticalCenter: parent.verticalCenter
    variant: "icon"
    focusable: true
    iconText: root.revealed ? "\u{f0209}" : "\u{f0208}"
    tooltipText: root.revealed ? "Hide password" : "Show password"
    // back to the field: the next key types on
    onClicked: {
      root.revealed = !root.revealed
      root.forceActiveFocus()
    }
  }

  background: BorderSurface {
    color: root._fill
    borderSpec: root._borderSpec

    layer.enabled: Style.fx.glow > 0 && root._focused
    layer.effect: Glow {}
  }
}
