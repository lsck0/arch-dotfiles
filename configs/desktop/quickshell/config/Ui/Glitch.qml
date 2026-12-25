import QtQuick
import Quickshell.Io
import qs.Commons

Item {
  id: root

  property Item source: null
  property real u_progress: 0

  readonly property int durationMs: Style.motion.base
  readonly property int rows: 48
  readonly property string shaderPath: Paths.shellDir + "/shaders/glitch.frag.qsb"

  property bool baked: false
  readonly property bool playing: anim.running

  signal finished()

  function play() {
    if (!root.baked || !root.source || !Style.motion.enabled || !Prefs.glitch || effect.status === ShaderEffect.Error) {
      root.finished()
      return
    }

    effect.u_seed = Math.random() * 100
    console.assert(root.durationMs > 0, "play: a glitch of no length", root.durationMs)
    console.assert(root.source !== root, "play: tears itself, not another item")
    anim.restart()
  }

  visible: playing

  FileView {
    path: root.shaderPath
    blockLoading: true
    printErrors: false
    onLoaded: root.baked = true
    onLoadFailed: root.baked = false
  }

  ShaderEffectSource {
    id: capture
    sourceItem: root.playing ? root.source : null
    hideSource: root.playing && effect.status !== ShaderEffect.Error
    live: true
    visible: false
  }

  ShaderEffect {
    id: effect
    anchors.fill: parent
    property variant source: capture
    property real u_progress: root.u_progress
    property real u_rows: root.rows
    property real u_seed: 0
    fragmentShader: root.baked ? Util.fileUrl(root.shaderPath) : ""
  }

  NumberAnimation {
    id: anim
    target: root
    property: "u_progress"
    from: 0
    to: 1
    duration: root.durationMs
    onFinished: {
      root.u_progress = 0
      root.finished()
    }
  }
}
