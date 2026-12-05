pragma Singleton
pragma ComponentBehavior: Bound
import QtQuick
import Quickshell.Io
import "Palette.js" as Palette

QtObject {
  id: root

  readonly property int baseSize: Theme.fontSize
  readonly property real scale: baseSize / 12.0

  function space(px) { return Math.max(0, Math.round(px * scale)) }
  function spaceReal(px) { return Math.max(0, px * scale) }

  property int gapsOut: 5

  component FxTokens: QtObject {
    readonly property real glow: Power.saver ? 0 : Theme.values.glowStrength
    readonly property color glowColor: Colors.accent
    readonly property int glowRadius: Math.max(2, Math.round(4 * root.scale))
    readonly property real scanlineOpacity: Power.saver ? 0 : Theme.values.scanlineOpacity
    readonly property int scanlineSpacing: Math.max(2, Theme.values.scanlineSpacing)
    readonly property bool brackets: Theme.values.cornerBrackets
    readonly property int bracketLen: root.space(7)
    readonly property int bracketWidth: Math.max(1, Math.round(1.5 * root.scale))
    readonly property real flicker: Power.saver ? 0 : Theme.values.crtFlicker
    readonly property real matrixRain: Power.saver ? 0 : Theme.values.matrixRain
  }
  readonly property FxTokens fx: FxTokens {}

  readonly property real normalFillAlpha: 0.04
  readonly property real hoverFillAlpha: 0.08
  readonly property real selectedFillAlpha: 0.16
  readonly property real pressedFillAlpha: 0.22
  readonly property real focusFillAlpha: 0.12
  readonly property real selectionFillAlpha: 0.35
  readonly property real tintFillAlpha: 0.16
  readonly property real actionFillAlpha: 0.10
  readonly property real actionHotFillAlpha: 0.20
  readonly property real actionDangerFillAlpha: 0.08

  // a resting control border is 3:1 on the background in every palette from 0.635 up
  readonly property real normalBorderAlpha: 0.65
  readonly property real hoverBorderAlpha: 0.80
  readonly property real focusBorderAlpha: 0.85
  readonly property real selectedBorderAlpha: 1.0

  readonly property int normalBorderWidth: Palette.BORDER_PX
  readonly property int hoverBorderWidth: Palette.BORDER_PX
  readonly property int focusBorderWidth: 2
  readonly property int selectedBorderWidth: 2

  function normalStateColor(foreground, accent) { return foreground || Colors.foreground }
  function hoverStateColor(foreground, accent) { return foreground || Colors.foreground }
  // selected text stays the foreground; the accent fill and the 2px accent border or bar mark the selection
  function selectedStateColor(foreground, accent) { return foreground || Colors.foreground }
  function selectedMarkColor(foreground, accent) { return accent || Colors.accent }
  function pressedStateColor(foreground, accent) { return accent || Colors.accent }
  function focusStateColor(foreground, accent) { return accent || Colors.accent }
  function selectionStateColor(foreground, accent) { return accent || Colors.accent }

  function normalFillFor(foreground, accent) { return Util.alpha(normalStateColor(foreground, accent), normalFillAlpha) }
  function hoverFillFor(foreground, accent) { return Util.alpha(hoverStateColor(foreground, accent), hoverFillAlpha) }
  function selectedFillFor(foreground, accent) { return Util.alpha(selectedMarkColor(foreground, accent), selectedFillAlpha) }
  function pressedFillFor(foreground, accent) { return Util.alpha(pressedStateColor(foreground, accent), pressedFillAlpha) }
  function focusFillFor(foreground, accent) { return Util.alpha(focusStateColor(foreground, accent), focusFillAlpha) }
  function selectionFillFor(foreground, accent) { return Util.alpha(selectionStateColor(foreground, accent), selectionFillAlpha) }
  // selected text in a field: the selection lies over the focus fill, so the text is conditioned for both stacked
  readonly property real selectionOverFocusAlpha: 1 - (1 - focusFillAlpha) * (1 - selectionFillAlpha)
  function selectionTextFor(foreground, accent) {
    return Colors.textOnFill(foreground || Colors.foreground, Util.alpha(selectionStateColor(foreground, accent), selectionOverFocusAlpha))
  }

  function normalBorderFor(foreground, accent) { return Util.alpha(normalStateColor(foreground, accent), normalBorderAlpha) }
  function hoverBorderFor(foreground, accent) { return Util.alpha(hoverStateColor(foreground, accent), hoverBorderAlpha) }

  readonly property color normalFill: normalFillFor(Colors.foreground, Colors.accent)
  readonly property color hoverFill: hoverFillFor(Colors.foreground, Colors.accent)
  readonly property color selectedFill: selectedFillFor(Colors.foreground, Colors.accent)
  readonly property color pressedFill: pressedFillFor(Colors.foreground, Colors.accent)
  readonly property color focusFill: focusFillFor(Colors.foreground, Colors.accent)
  readonly property color normalBorderColor: normalBorderFor(Colors.foreground, Colors.accent)
  readonly property color hoverBorderColor: hoverBorderFor(Colors.foreground, Colors.accent)

  function controlFill(focused, hot, foreground, accent) {
    if (focused) return focusFillFor(foreground || Colors.foreground, accent || Colors.accent)
    if (hot) return hoverFillFor(foreground || Colors.foreground, accent || Colors.accent)
    return normalFillFor(foreground || Colors.foreground, accent || Colors.accent)
  }

  component RowTokens: QtObject {
    readonly property int list: root.space(36)
    readonly property int control: root.space(32)
  }
  readonly property RowTokens row: RowTokens {}

  // a hover panel's window: the card and the neck on either side that fillets it into the bar
  component PanelWidthTokens: QtObject {
    readonly property int narrow: root.space(340) + root.shape.neck * 4
    readonly property int normal: root.space(384) + root.shape.neck * 4
    readonly property int wide: root.space(480) + root.shape.neck * 4
  }
  readonly property PanelWidthTokens panelWidth: PanelWidthTokens {}

  component EmphasisTokens: QtObject {
    readonly property real strong: 1.0
    readonly property real dim: 0.7
    // strokes and decoration only: dimmed text is Colors.textDim, which stays readable on light themes
    readonly property real faint: 0.45
    readonly property real disabled: 0.3
  }
  readonly property EmphasisTokens emphasis: EmphasisTokens {}

  component SpacingTokens: QtObject {
    readonly property int hair: 1
    readonly property int xxs: root.space(2)
    readonly property int xs: root.space(4)
    readonly property int sm: root.space(8)
    readonly property int md: root.space(12)
    readonly property int lg: root.space(16)
    readonly property int xl: root.space(24)
    readonly property int xxl: root.space(32)

    readonly property int controlGap: md
    readonly property int controlPaddingX: lg
    readonly property int controlPaddingY: root.space(10)
    readonly property int inputPaddingY: root.space(10)
    readonly property int panelPadding: root.space(20)
  }
  readonly property SpacingTokens spacing: SpacingTokens {}

  // one ladder of radii, each step about half the padding it sits in, so nested corners stay concentric
  component ShapeTokens: QtObject {
    // rows, fields, buttons, tooltips, fills, gauges and the cursor brackets on them
    readonly property int data: root.space(8)
    // cards, panels and popups
    readonly property int surface: root.space(14)
    // clearance a card keeps clear of its rounded corner for a mark set into it
    readonly property int chamfer: root.space(8)
    readonly property int neck: root.space(10)
  }
  readonly property ShapeTokens shape: ShapeTokens {}

  component SurfaceTokens: QtObject {
    readonly property int padding: root.spacing.panelPadding
    readonly property int borderWidth: Palette.BORDER_PX
    readonly property real ruleAlpha: 0.5
    // the one hairline every surface is outlined with, in the foreground colour
    readonly property real edgeAlpha: Palette.EDGE_ALPHA
    // a divider inside a surface: quieter than the edge around it, room does most of the separating
    readonly property real dividerAlpha: 0.12
  }
  readonly property SurfaceTokens surface: SurfaceTokens {}

  component TranslucencyTokens: QtObject {
    readonly property bool light: Palette.isLight([Colors.background.r, Colors.background.g, Colors.background.b],
      Theme.values.lightLuminance)
    readonly property real shell: Math.min(1, (light ? Palette.OPACITY_SHELL_LIGHT : Palette.OPACITY_SHELL)
      + Theme.values.opacityBoost)
    readonly property real scrim: 0.55
  }
  readonly property TranslucencyTokens translucency: TranslucencyTokens {}

  // one set for the whole shell, all 0 under the power saver or with fx_motion off; unhurried, every curve settles
  // without overshoot
  component MotionTokens: QtObject {
    readonly property bool enabled: !Power.saver && Prefs.motion
    // hover and press fills, focus rings, list selection, knob size
    readonly property int fast: enabled ? 140 : 0
    // every surface's enter and every value change
    readonly property int base: enabled ? 260 : 0
    // every exit and every fade that gives way to a surface
    readonly property int exit: enabled ? 200 : 0
    // content travelling a distance: a pill's trailing edge, a carousel, a workspace
    readonly property int slow: enabled ? 380 : 0
    // palette fade, wallpaper reveal, pulses, sweeps
    readonly property int ambient: enabled ? 900 : 0
    // an opening surface's row stagger
    readonly property int boot: enabled ? 340 : 0
    // a panel replacing another runs its enter and exit at this rate
    readonly property real switchRate: 0.3
    // the one distance a tooltip, popup, OSD, alert or toast enters from
    readonly property int travel: root.space(6)
    readonly property int fastEasing: Easing.OutCubic
    readonly property int ambientEasing: Easing.InOutSine
    // Hyprland's enter and exit curves (md3_decel, menu_accel): every enter and move, every exit
    readonly property var enter: [0.05, 0.7, 0.1, 1, 1, 1]
    readonly property var leave: [0.38, 0.04, 1, 0.07, 1, 1]

    // a fade's duration and curve by its direction: base on enter, exit on the way out
    function fadeMs(entering) { return entering ? base : exit }
    function curve(entering) { return entering ? enter : leave }
  }
  readonly property MotionTokens motion: MotionTokens {}

  readonly property string fontFamily: Theme.fontFamily
  property string resolvedFontFamily: Theme.fontFamily
  readonly property string iconFontFamily: "0xProto Nerd Font"
  property string resolvedIconFontFamily: "0xProto Nerd Font"

  component FontTokens: QtObject {
    readonly property string family: root.resolvedFontFamily
    readonly property string iconFamily: root.resolvedIconFontFamily

    readonly property int captionFloor: Theme.fontSizeMin
    readonly property int caption: Math.max(captionFloor, root.baseSize - 1)
    readonly property int bodySmall: caption
    readonly property int body: root.baseSize
    readonly property int subtitle: title
    readonly property int title: root.baseSize + 2
    readonly property int heading: root.baseSize + 4
    readonly property int display: root.baseSize * 2
    readonly property int displayLarge: display
    readonly property int hero: Math.round(root.baseSize * 10 / 3)
    readonly property int icon: root.baseSize + 2
    readonly property int iconSmall: Math.max(1, root.baseSize - 1)
  }
  readonly property FontTokens font: FontTokens {}

  readonly property real headerTracking: 1.6 * scale
  readonly property real labelTracking: 0.6 * scale
  readonly property real displayTracking: -0.5 * scale

  component BarTokens: QtObject {
    readonly property int sizeHorizontal: root.space(34)
    readonly property int iconSlot: root.space(30)
    readonly property int iconCanvas: root.space(16)
    readonly property int iconFont: root.baseSize + 2
    readonly property int statusSlot: root.space(22)

    readonly property int itemPaddingX: Math.round((iconSlot - iconCanvas) / 2)
    readonly property int itemGap: root.spacing.xs
    readonly property int groupGap: root.spacing.lg
    readonly property int pillInset: root.spacing.xs
  }
  readonly property BarTokens bar: BarTokens {}

  property Process gapsOutProc: Process {
    command: ["hyprctl", "-j", "getoption", "general:gaps_out"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        // outside Hyprland (settings-only under Plasma) hyprctl prints a plain error, no JSON: the default stays quietly
        const raw = String(text || "").trim()
        if (raw.charAt(0) !== "{") return
        try {
          const json = JSON.parse(raw)
          const parts = String(json.css || "").match(/-?\d+(?:\.\d+)?/g) || []
          const n = parts.length > 0 ? Number(parts[0]) : Number(json.int)
          if (isFinite(n) && n >= 0) root.gapsOut = Math.max(0, Math.round(n / 2))
        } catch (e) {
          console.warn("Style: gaps_out parse failed:", e)
        }
      }
    }
  }

  property Process fcMatchIconProc: Process {
    command: ["fc-match", "-f", "%{family[0]}", root.iconFontFamily]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var name = String(text || "").trim()
        if (name.length === 0) return
        root.resolvedIconFontFamily = name
        if (name !== root.iconFontFamily)
          console.warn("Style: icon font '" + root.iconFontFamily
            + "' is not installed; fc-match resolved to '" + name
            + "'. Every glyph in the shell will be a substitution.")
      }
    }
  }

  property Process fcMatchUiProc: Process {
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var name = String(text || "").trim()
        if (name.length === 0) return
        root.resolvedFontFamily = name
        if (name !== root.fontFamily)
          console.warn("Style: UI font '" + root.fontFamily
            + "' is not installed; fc-match resolved to '" + name + "'.")
      }
    }
  }

  function resolveUiFont() {
    fcMatchUiProc.running = false
    fcMatchUiProc.command = ["fc-match", "-f", "%{family[0]}", root.fontFamily]
    fcMatchUiProc.running = true
  }

  onFontFamilyChanged: resolveUiFont()

  Component.onCompleted: {
    root.gapsOutProc.running = true
    fcMatchIconProc.running = true
    resolveUiFont()
  }
}
