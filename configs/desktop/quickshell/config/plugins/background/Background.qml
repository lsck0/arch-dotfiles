pragma ComponentBehavior: Bound
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Ui

Item {
  id: root

  component Wallpaper: Image {
    anchors.fill: parent
    fillMode: Image.PreserveAspectCrop
    asynchronous: true
    // all three frames cache: a reveal cut short hands its incoming image to the old frame without a reload
    cache: true
  }

  readonly property string currentBackgroundLink: Paths.wal + "/wallpaper"

  property string currentBackground: ""
  property string displayedBackground: ""
  property string incomingBackground: ""
  property string oldBackground: ""
  property bool finishingTransition: false
  property int backgroundVersion: 0
  property int revealStartedVersion: -1
  property real revealProgress: 1

  // a feathered slanted wedge opens over the new image while the old dims; motion off makes it instant
  readonly property int duration: Style.motion.ambient
  readonly property int easing: Easing.InOutCubic
  // the palette follows when the wedge is half open
  readonly property real paletteCue: 0.5
  // horizontal run of the wedge edge per unit of height, leaning right at the top
  readonly property real slant: 0.18
  readonly property int feather: Style.space(56)
  // the mask is a soft gradient, so it renders at a fraction of the output's pixels
  readonly property real maskResolution: 0.5
  readonly property real zoom: 0.04
  readonly property real dim: 0.25
  readonly property int edgeWidth: Math.max(1, Math.round(Style.scale))
  readonly property int edgeGlow: Style.space(14)
  readonly property real edgeAlpha: Style.emphasis.dim
  readonly property real edgeGlowAlpha: 0.3

  readonly property bool revealing: incomingBackground !== "" && revealProgress < 1
  onRevealProgressChanged: if (revealProgress >= paletteCue) Colors.syncHold = false

  function refreshBackground() {
    console.assert(root.currentBackgroundLink.charAt(0) === "/", "refreshBackground: the link is not absolute", root.currentBackgroundLink)
    if (!readlinkProc.running) readlinkProc.running = true
  }

  function setBackground(path) {
    path = String(path || "").trim()
    if (!path || path === currentBackground) return
    currentBackground = path
    backgroundVersion += 1
    revealStartedVersion = -1

    revealAnimation.stop()
    finishingTransition = false
    console.assert(!revealAnimation.running, "setBackground: the last reveal still runs", revealProgress)
    console.assert(displayedBackground !== "" || incomingBackground === "", "setBackground: an image comes in over nothing", incomingBackground)

    if (!displayedBackground) {
      oldBackground = ""
      incomingBackground = ""
      displayedBackground = path
      revealProgress = 1
      return
    }

    // mid-reveal the half-open incoming one is what shows: the next wipe starts from it, not from the one before
    oldBackground = revealing && revealProgress > 0 ? incomingBackground : displayedBackground
    incomingBackground = path
    revealProgress = 0
    Colors.syncHold = Style.motion.enabled
    console.assert(oldBackground !== "", "setBackground: the reveal opens over nothing", path)
    console.assert(revealStartedVersion !== backgroundVersion, "setBackground: the reveal counts as started already", backgroundVersion)
  }

  function endTransition() {
    revealAnimation.stop()
    finishingTransition = false
    incomingBackground = ""
    oldBackground = ""
    revealProgress = 1
    Colors.syncHold = false
    console.assert(!transitionWatchdog.running, "endTransition: the watchdog would swap a finished image", currentBackground)
    console.assert(displayedBackground !== "", "endTransition: no image is left", currentBackground)
    console.assert(!Colors.syncHold, "endTransition: the palette is held with no reveal running")
  }

  // an undecodable wallpaper keeps the displayed one and lets the same path be set again
  function abortReveal(path) {
    if (!path || path !== incomingBackground) return
    console.warn("Background: cannot decode", path)
    currentBackground = displayedBackground
    console.assert(currentBackground !== path, "abortReveal: the broken image stays the current one", path)
    console.assert(displayedBackground !== "", "abortReveal: nothing to fall back to", path)
    endTransition()
  }

  // only once every screen holds the new image in its base frame; one screen first would blank the slower ones
  function finishTransition() {
    console.assert(!finishingTransition || displayedBackground === currentBackground,
      "finishTransition: the base frame holds an older image", displayedBackground)
    console.assert(!finishingTransition || incomingBackground !== "", "finishTransition: a transition ends that never began", currentBackground)
    console.assert(!finishingTransition || !revealAnimation.running, "finishTransition: the reveal is still opening", revealProgress)
    if (finishingTransition && screenPanels.instances.every(p => p.displayedReady)) endTransition()
  }

  function startReveal(panel) {
    if (!incomingBackground) return
    console.assert(displayedBackground !== "", "startReveal: no image under the wedge", incomingBackground)
    console.assert(revealStartedVersion <= backgroundVersion, "startReveal: a reveal of an image not set yet", revealStartedVersion)
    panel.maskReady = true
    if (revealStartedVersion === backgroundVersion) return
    revealStartedVersion = backgroundVersion
    revealAnimation.restart()
    console.assert(incomingBackground === currentBackground, "startReveal: an older image is revealed", incomingBackground)
    console.assert(!finishingTransition, "startReveal: the last transition is not over", incomingBackground)
  }

  Process {
    id: readlinkProc
    command: ["readlink", "-f", root.currentBackgroundLink]
    stdout: StdioCollector {
      onStreamFinished: root.setBackground(String(text || "").trim())
    }
  }

  IpcHandler {
    target: "background"

    function set(path: string): string {
      if (!path.trim()) return "no path"
      root.setBackground(path)
      return "ok"
    }
  }

  NumberAnimation {
    id: revealAnimation
    target: root
    property: "revealProgress"
    from: 0
    to: 1
    duration: root.duration
    easing.type: root.easing

    onFinished: {
      if (root.incomingBackground) {
        root.displayedBackground = root.currentBackground || root.incomingBackground
        root.finishingTransition = true
        root.finishTransition()
      }

      root.revealProgress = 1
      Colors.syncHold = false
    }
  }

  // a transition that never completes would keep the old image and the hidden desktop quote until a restart
  Timer {
    id: transitionWatchdog
    interval: root.duration + 10000
    onTriggered: {
      console.warn("Background: transition to", root.currentBackground, "stuck, swapping without the reveal")
      root.displayedBackground = root.currentBackground
      root.endTransition()
    }
  }

  onIncomingBackgroundChanged: incomingBackground ? transitionWatchdog.restart() : transitionWatchdog.stop()

  Component.onCompleted: refreshBackground()

  Variants {
    id: screenPanels
    model: Quickshell.screens

    PanelWindow {
      id: panel
      required property var modelData

      screen: modelData
      anchors { top: true; bottom: true; left: true; right: true }
      color: "transparent"

      ScreenMoveRemap { id: screenGuard; window: panel }
      visible: !screenGuard.remapping

      property bool maskReady: false
      readonly property bool displayedReady: displayedFrame.status === Image.Ready

      readonly property real outputScale:
        modelData && modelData.devicePixelRatio ? modelData.devicePixelRatio : 1
      readonly property size decodeSize: Qt.size(
        Math.ceil(width * outputScale), Math.ceil(height * outputScale))

      // a status handler still sees this binding's previous value, so the reveal follows the binding itself;
      // deferred, since startReveal flips maskReady, which this binding reads
      readonly property bool revealReady: root.incomingBackground !== "" && !maskReady && incomingFrame.status === Image.Ready
      onRevealReadyChanged: if (revealReady) Qt.callLater(tryReveal)

      function tryReveal() {
        if (revealReady) root.startReveal(panel)
      }

      WlrLayershell.namespace: "quickshell-background"
      WlrLayershell.layer: WlrLayer.Background
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
      exclusionMode: ExclusionMode.Ignore

      Item {
        id: content
        anchors.fill: parent

        Wallpaper {
          id: displayedFrame
          source: Util.fileUrl(root.displayedBackground)
          sourceSize: panel.decodeSize
          onStatusChanged: root.finishTransition()
        }

        Wallpaper {
          source: Util.fileUrl(root.oldBackground)
          sourceSize: panel.decodeSize
          visible: root.oldBackground !== "" && root.revealProgress < 1
        }

        Rectangle {
          anchors.fill: parent
          visible: root.oldBackground !== "" && root.revealing && panel.maskReady
          color: Colors.wallpaperShadow
          opacity: root.dim * root.revealProgress
        }

        Item {
          anchors.fill: parent
          visible: root.incomingBackground !== "" && incomingFrame.status === Image.Ready && (root.revealProgress >= 1 || panel.maskReady)
          layer.enabled: root.revealing
          layer.smooth: true
          layer.effect: FadeMask { maskSource: revealMask }

          Wallpaper {
            id: incomingFrame
            source: Util.fileUrl(root.incomingBackground)
            sourceSize: panel.decodeSize
            scale: 1 + root.zoom * (1 - root.revealProgress)

            onStatusChanged: if (status === Image.Error) root.abortReveal(root.incomingBackground)
          }
        }
      }

      // the wedge in a frame rotated by its slant: the core and the two feathers are plain rectangles across it
      Item {
        id: wedge
        anchors.fill: parent
        visible: false

        readonly property real angle: Math.atan(root.slant)
        readonly property real diagonal: Math.hypot(width, height)
        readonly property real reach:
          width / 2 * Math.cos(angle) + height / 2 * Math.sin(angle) + root.feather
        readonly property real half: reach * root.revealProgress
        readonly property real soft: Math.min(root.feather, half)
        readonly property real core: half - soft
        readonly property real edge: half - soft / 2
      }

      Item {
        id: revealMask
        anchors.fill: parent
        visible: false
        layer.enabled: root.revealing
        layer.textureSize: Qt.size(Math.ceil(width * root.maskResolution),
          Math.ceil(height * root.maskResolution))

        Item {
          width: wedge.diagonal
          height: wedge.diagonal
          anchors.centerIn: parent
          rotation: wedge.angle * 180 / Math.PI

          Rectangle {
            x: parent.width / 2 - wedge.core
            width: wedge.core * 2
            height: parent.height
            color: "white"
          }

          // the two feathers, white towards the core
          Repeater {
            model: [-1, 1]

            Rectangle {
              id: feather
              required property int modelData
              x: modelData < 0 ? parent.width / 2 - wedge.half : parent.width / 2 + wedge.core
              width: wedge.soft
              height: parent.height
              gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0; color: feather.modelData < 0 ? "transparent" : "white" }
                GradientStop { position: 1; color: feather.modelData < 0 ? "white" : "transparent" }
              }
            }
          }
        }
      }

      // hairlines with a gradient halo instead of a blurred layer, gone once the wedge covers the screen
      Item {
        width: wedge.diagonal
        height: wedge.diagonal
        anchors.centerIn: parent
        rotation: wedge.angle * 180 / Math.PI
        visible: root.revealing && panel.maskReady
        opacity: root.edgeAlpha * (wedge.soft / root.feather) * (1 - root.revealProgress)

        Repeater {
          model: [-1, 1]

          Item {
            required property int modelData
            x: parent.width / 2 + modelData * wedge.edge - width / 2
            width: root.edgeGlow * 2
            height: parent.height

            Rectangle {
              anchors.fill: parent
              visible: Style.fx.glow > 0
              opacity: root.edgeGlowAlpha * Math.min(1, Style.fx.glow)
              gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0; color: Util.alpha(Colors.accent2, 0) }
                GradientStop { position: 0.5; color: Colors.accent2 }
                GradientStop { position: 1; color: Util.alpha(Colors.accent2, 0) }
              }
            }

            Rectangle {
              anchors.horizontalCenter: parent.horizontalCenter
              width: root.edgeWidth
              height: parent.height
              color: Colors.accent2
            }
          }
        }
      }

      Connections {
        target: root

        function onIncomingBackgroundChanged() {
          console.assert(root.incomingBackground === "" || root.incomingBackground === root.currentBackground,
            "onIncomingBackgroundChanged: the image coming in is not the one set", root.incomingBackground)
          console.assert(root.incomingBackground !== root.displayedBackground || root.incomingBackground === "",
            "onIncomingBackgroundChanged: the image opens over itself", root.incomingBackground)
          panel.maskReady = false
        }
      }
    }
  }
}
