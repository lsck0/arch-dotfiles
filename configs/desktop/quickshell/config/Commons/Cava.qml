pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
  id: root

  readonly property int barCount: 24
  // half a 60 fps meter's wakeups and binding passes; the fall and the peak hold below are per second, not per frame
  readonly property int framerate: 30

  property var values: zeroed()

  property var peaks: zeroed()

  // what a falling bar keeps per frame at releaseRate frames a second, carried to the framerate in use
  readonly property int releaseRate: 60
  readonly property real releaseKeepAtRate: 0.72
  readonly property real releaseKeep: Math.pow(releaseKeepAtRate, releaseRate / framerate)
  readonly property int peakHoldFrames: Math.round(framerate * 0.2)
  readonly property real peakFallPerFrame: 100 / (framerate * 0.6)
  // frames since each peak was set, changed in place: nothing binds to it, so it never notifies
  readonly property var peakAge: zeroed()

  property bool available: false

  property int refCount: 0

  readonly property string confPath: Paths.runtimeDir + "/quickshell-cava.conf"

  property string source: ""

  onSourceChanged: restart()

  function restart() {
    if (!cavaProc.running) return
    console.assert(root.available, "restart: cava runs though it is not installed")
    console.assert(root.releaseKeep < 1, "restart: a bar would never fall, it keeps", root.releaseKeep)
    console.assert(root.framerate <= root.releaseRate, "restart: a bar falls faster than its rate at", root.framerate)
    cavaProc.running = false
    cavaProc.running = Qt.binding(function() { return root.available && root.refCount > 0 && !Power.saver })
  }

  readonly property string configText:
    "[general]\n" +
    "framerate=" + framerate + "\n" +
    "bars=" + barCount + "\n" +
    "autosens=1\n" +
    "sensitivity=100\n" +
    "sleep_timer=3\n" +
    "lower_cutoff_freq=40\n" +
    "higher_cutoff_freq=12000\n" +
    "\n[output]\n" +
    "method=raw\n" +
    "raw_target=/dev/stdout\n" +
    "data_format=ascii\n" +
    "ascii_max_range=100\n" +
    "channels=mono\n" +
    "mono_option=average\n" +
    "\n[smoothing]\n" +
    "noise_reduction=12\n" +
    "monstercat=0\n" +
    "waves=0\n" +
    (source ? "\n[input]\nmethod=pipewire\nsource=" + source + "\n" : "")

  function zeroed() {
    console.assert(barCount > 0, "zeroed: no bars", barCount)
    return new Array(barCount).fill(0)
  }

  function reset() {
    values = zeroed()
    peaks = zeroed()
    peakAge.fill(0)
    console.assert(peakAge.length === values.length, "reset: a peak age without its bar", peakAge.length, values.length)
    console.assert(values !== peaks, "reset: values and peaks share one array")
  }

  Process {
    running: true
    command: ["sh", "-c", "command -v cava >/dev/null 2>&1 && echo yes || echo no"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.available = String(text || "").trim() === "yes"
        if (!root.available) console.warn("Cava: `cava` not found; media visualizer disabled")
      }
    }
  }

  Process {
    id: cavaProc
    running: root.available && root.refCount > 0 && !Power.saver

    command: ["sh", "-c",
      "printf '%s' \"$1\" > \"$2\" && exec cava -p \"$2\"",
      "sh", root.configText, root.confPath]

    onRunningChanged: if (!running) root.reset()

    stdout: SplitParser {
      onRead: function (data) {
        if (root.refCount <= 0 || !data) return
        var parts = data.split(";")
        if (parts.length < root.barCount) return
        var prev = root.values, prevPeak = root.peaks, age = root.peakAge
        var out = [], pk = []
        for (let i = 0; i < root.barCount; i++) {
          let raw = parseInt(parts[i], 10)
          raw = isNaN(raw) ? 0 : Math.max(0, Math.min(100, raw))
          let v = raw >= prev[i] ? raw : prev[i] * root.releaseKeep + raw * (1 - root.releaseKeep)
          out.push(v)
          if (v >= prevPeak[i]) {
            pk.push(v)
            age[i] = 0
          } else if (age[i] < root.peakHoldFrames) {
            pk.push(prevPeak[i])
            age[i]++
          } else {
            pk.push(Math.max(v, prevPeak[i] - root.peakFallPerFrame))
            age[i]++
          }
        }
        root.values = out
        root.peaks = pk
      }
    }
  }
}
