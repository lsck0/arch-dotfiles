pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons

// Variants: plain (fill on hover), icon (square glyph), action ("[ LABEL ]"), chip (choice in a row).
BorderSurface {
  id: root

  property string variant: "plain"

  property string text: ""
  // action and chip labels render uppercase; a chip holding a name (a player, scene, device, app action) opts out
  property bool upper: true
  // mixed case after an uppercased label: a unit, which the casing would garble
  property string suffix: ""
  property string iconText: ""
  property string tooltipText: ""

  property bool selected: false
  property bool active: false
  property bool danger: false
  property bool hasCursor: false
  // the action this button started still runs: a spinner leads the label
  property bool busy: false
  property bool focusable: false
  property bool focused: activeFocus
  property bool bordered: false
  // destructive: clicked fires only once a press armed it and Y/ENTER or a second click confirmed (ConfirmArm)
  property bool confirm: false
  readonly property bool armed: arm.armed
  // a confirm waiting for its answer, its own (armed) or a caller's: a chip takes the warn tint, danger the urgent one
  property bool confirming: armed

  property color foreground: variant === "action" || variant === "chip" ? Colors.menu.text : Colors.foreground
  property color background: "transparent"
  property color accent: variant === "icon" ? foreground : Colors.accent

  property string fontFamily: variant === "icon" ? Style.font.iconFamily : Style.font.family
  property real fontSize: variant === "icon" ? Style.font.icon
    : variant === "plain" ? Style.font.body
    : Style.font.caption
  property real iconSize: variant === "action" ? Style.font.caption : Style.font.icon
  property real size: Math.max(Style.space(22), fontSize + Style.spacing.xs * 2)
  property real minimumWidth: variant === "chip" ? Style.space(40) : 0
  property real horizontalPadding: variant === "plain" ? Style.spacing.controlPaddingX
    : variant === "action" ? Style.spacing.md
    : variant === "chip" ? Style.spacing.sm
    : 0
  property real verticalPadding: variant === "plain" ? Style.spacing.controlPaddingY : 0

  signal clicked()
  signal rightClicked()

  readonly property bool isIcon: variant === "icon"
  readonly property bool isAction: variant === "action"
  readonly property bool isChip: variant === "chip"
  readonly property bool hot: (mouseArea.containsMouse || hasCursor) && enabled
  readonly property real _dangerFillAlpha: 0.28
  readonly property real _dangerHotFillAlpha: 0.40
  readonly property bool _tinted: isChip && (danger || confirming)
  readonly property color _tint: confirming ? Colors.warn : Colors.urgent
  // a tinted label stays readable on its own fill, the hot one included; only a tinted button pays for the walk
  readonly property color _tintedText: _tinted ? Colors.textOnFill(_tint, Util.alpha(_tint, _dangerHotFillAlpha))
    : isAction && !Qt.colorEqual(foreground, Colors.menu.text)
      ? Colors.textOnFill(foreground, Util.alpha(foreground, Style.actionHotFillAlpha + Style.actionDangerFillAlpha))
    : foreground
  readonly property bool _showFocusRing: (focusable || isAction) && activeFocus

  function press(event) {
    console.assert(["plain", "icon", "action", "chip"].includes(root.variant), "press: no such variant", root.variant)
    console.assert(root.enabled, "press: a disabled button was pressed", root.text)
    if (!root.confirm) root.clicked()
    else if (!event || !event.isAutoRepeat) arm.press(event !== null)
  }

  ConfirmArm { id: arm; onConfirmed: root.clicked() }
  onConfirmChanged: arm.disarm()
  onActiveFocusChanged: if (!activeFocus) arm.disarm()

  activeFocusOnTab: focusable
  Keys.onReturnPressed: function(event) { if (focusable) root.press(event) }
  Keys.onEnterPressed: function(event) { if (focusable) root.press(event) }
  Keys.onSpacePressed: function(event) { if (focusable) root.press(event) }
  Keys.onPressed: function(event) { arm.answer(event) }

  leftPadding: horizontalPadding
  rightPadding: horizontalPadding
  topPadding: verticalPadding
  bottomPadding: verticalPadding

  implicitWidth: isIcon ? size : Math.max(minimumWidth, row.implicitWidth + (horizontalPadding + _reservedBorder) * 2)
  implicitHeight: isIcon ? size
    : isAction || isChip ? Style.row.control
    : row.implicitHeight + (verticalPadding + _reservedBorder) * 2
  opacity: enabled ? 1 : (isAction || isChip ? Style.emphasis.disabled : 1)

  readonly property var _focusBorderSpec: Border.controlSpec("focus", root.foreground, root.accent)
  readonly property var _hoverBorderSpec: Border.controlSpec("hover-cursor", root.foreground, root.accent)
  readonly property var _selectedBorderSpec: Border.controlSpec("selected", root.foreground, root.accent)
  readonly property var _normalBorderSpec: Border.controlSpec("normal", root.foreground, root.accent)
  readonly property real _reservedBorder: isPlain ? Math.max(
    focusable ? Border.width(_focusBorderSpec) : 0,
    Border.width(_hoverBorderSpec),
    Border.width(_selectedBorderSpec),
    bordered ? Border.width(_normalBorderSpec) : 0) : 0
  readonly property bool isPlain: variant === "plain"
  readonly property bool _upper: (isAction || isChip) && upper

  borderSpec: isAction ? (activeFocus ? Border.flat(Util.alpha(foreground, Style.focusBorderAlpha), Style.focusBorderWidth) : Border.none())
    : isChip ? (focused ? Border.flat(Util.alpha(Colors.accent, Style.focusBorderAlpha), Style.focusBorderWidth)
      : hasCursor && !selected ? Border.flat(Style.hoverBorderColor, Style.hoverBorderWidth)
      : Border.none())
    : _showFocusRing ? _focusBorderSpec
    // a pointer hover is the fill alone; the keyboard cursor also takes the outline, so it reads without a pointer
    : (hasCursor && enabled || hot && bordered) && (isPlain || bordered) ? _hoverBorderSpec
    : selected && isPlain ? _selectedBorderSpec
    : bordered ? _normalBorderSpec
    : Border.none()

  color: isAction ? Util.alpha(foreground, (hot || activeFocus ? Style.actionHotFillAlpha : Style.actionFillAlpha)
    + (danger ? Style.actionDangerFillAlpha : 0))
    : isChip ? (_tinted ? Util.alpha(_tint, hot ? _dangerHotFillAlpha : _dangerFillAlpha)
      : selected ? Colors.menu.selectedBackground
      : mouseArea.pressed ? Style.pressedFill
      : hot ? Style.hoverFill
      : Style.normalFill)
    : mouseArea.pressed && isPlain ? Style.pressedFillFor(foreground, accent)
    : _showFocusRing ? Style.focusFillFor(foreground, accent)
    : hot ? Style.hoverFillFor(foreground, accent)
    : (selected || active) && isPlain ? Style.selectedFillFor(foreground, accent)
    : background

  Behavior on color { ColorAnimation { duration: Style.motion.fast; easing.type: Style.motion.fastEasing } }

  transformOrigin: Item.Center
  scale: mouseArea.pressed && !isIcon ? 0.98 : 1.0
  Behavior on scale { NumberAnimation { duration: Style.motion.fast; easing.type: Style.motion.fastEasing } }

  layer.enabled: Style.fx.glow > 0 && isPlain && (_showFocusRing || selected || active)
  layer.effect: Glow {}

  readonly property color _textColor: !enabled && isIcon ? Util.alpha(foreground, Style.emphasis.faint)
    : isChip && selected && !_tinted ? Colors.menu.selectedText
    : _tintedText
  readonly property bool _textGlow: Style.fx.glow > 0 && enabled
    && (isIcon ? (_showFocusRing || hot) : isAction && hot)

  // a selected chip is marked like an on PanelRow: its fill and a bar on the left edge, no outline
  SelectedMark { visible: root.isChip && root.selected; accent: root.accent }

  PanelToolTip {
    visible: root.tooltipText !== "" && mouseArea.containsMouse
    text: root.tooltipText
  }

  Row {
    id: row
    anchors.centerIn: parent
    spacing: root.isAction ? Style.spacing.xs : Style.spacing.controlGap

    Label {
      visible: root.iconText !== ""
      anchors.verticalCenter: parent.verticalCenter
      text: root.iconText
      color: root._textColor
      font.family: root.isPlain ? root.fontFamily : Style.font.iconFamily
      font.pixelSize: root.isIcon ? root.fontSize : root.iconSize
      layer.enabled: root.isIcon && root._textGlow
      layer.effect: Glow {}
    }

    BusyMark {
      id: busyMark
      visible: root.busy
      anchors.verticalCenter: parent.verticalCenter
      color: root._textColor
      font.pixelSize: root.fontSize
    }

    Label {
      visible: root.text !== ""
      anchors.verticalCenter: parent.verticalCenter
      width: root.isChip
        ? Math.min(implicitWidth, root.width - Style.spacing.xs * 2 - (suffixLabel.visible ? suffixLabel.implicitWidth + row.spacing : 0)
          - (root.busy ? busyMark.implicitWidth + row.spacing : 0))
        : implicitWidth
      horizontalAlignment: Text.AlignHCenter
      elide: root.isChip ? Text.ElideRight : Text.ElideNone
      text: root.isAction ? "[ " + root.text + (root.armed ? "?" : "") + " ]" : root.text + (root.armed ? "?" : "")
      color: root._textColor
      font.family: root.fontFamily
      font.pixelSize: root.fontSize
      font.bold: root.selected && root.isPlain
      font.capitalization: root._upper ? Font.AllUppercase : Font.MixedCase
      font.letterSpacing: root._upper ? Style.labelTracking : 0
      layer.enabled: root.isAction && root._textGlow
      layer.effect: Glow { shadowColor: root.foreground }
    }

    Label {
      id: suffixLabel
      visible: root.suffix !== ""
      anchors.verticalCenter: parent.verticalCenter
      text: root.suffix
      color: root._textColor
      font.family: root.fontFamily
      font.pixelSize: root.fontSize
    }
  }

  MouseArea {
    id: mouseArea
    anchors.fill: parent
    enabled: root.enabled
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    acceptedButtons: Qt.LeftButton | Qt.RightButton
    onClicked: function(mouse) {
      // a chip keeps the keyboard focus where it was, its ring only follows the keyboard
      if (root.focusable && !root.isChip) root.forceActiveFocus()
      if (mouse.button === Qt.RightButton) root.rightClicked()
      else root.press(null)
    }
  }
}
