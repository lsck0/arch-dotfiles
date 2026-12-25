import QtQuick
import Quickshell.Io

QtObject {
  id: root

  property var command: []
  property int intervalMs: 0
  property int minAgeMs: 0
  property real lastRunMs: 0
  property bool streaming: false
  property alias running: proc.running
  // backoff for retryStart, the last delay repeating; empty means no retries
  property var retryDelaysMs: []
  property int retryCount: 0
  // the current run printed something to decode; a run that ends without it fails
  property bool decoded: false
  // a run asked for while one runs, which may have read old data: run once more after it
  property bool again: false
  readonly property int outputGraceMs: 1000

  signal parsed(var data)
  signal failed(string error)

  function run() {
    console.assert(command.length > 0, "run: no command")
    console.assert(!streaming || intervalMs === 0, "run: a stream that is also polled", command[0])
    if (proc.running) {
      again = true
      return
    }
    proc.running = true
  }

  // the queued run starts once the last one's output is decoded or given up on
  function runAgain() {
    if (!again || proc.running) return
    again = false
    run()
    console.assert(!again, "runAgain: the queued run queued itself again", command[0])
  }

  function refresh() {
    console.assert(minAgeMs >= 0, "refresh: a negative age", minAgeMs)
    console.assert(intervalMs === 0 || minAgeMs <= intervalMs,
      "refresh: every other poll would be dropped", minAgeMs, intervalMs)
    if (minAgeMs > 0 && Date.now() - lastRunMs < minAgeMs) return
    run()
  }

  // run again after the next backoff delay; output that is no JSON retries on its own
  function retryStart() {
    console.assert(retryCount >= 0, "retryStart: a negative number of retries", retryCount)
    if (retryDelaysMs.length === 0) return
    console.assert(retryDelaysMs[0] > 0, "retryStart: retries without a pause", retryDelaysMs)
    console.assert(retryDelaysMs[retryDelaysMs.length - 1] >= retryDelaysMs[0],
      "retryStart: the backoff grows shorter", retryDelaysMs)
    retryTimer.interval = retryDelaysMs[Math.min(retryCount, retryDelaysMs.length - 1)]
    retryTimer.restart()
  }

  function retryStop() {
    console.assert(retryDelaysMs.length > 0, "retryStop: no retries were asked for", command[0])
    retryCount = 0
    retryTimer.stop()
    console.assert(!retryTimer.running, "retryStop: a retry is still due", command[0])
  }

  function decode(text) {
    console.assert(typeof text === "string", "decode: takes a run's text, not", text)
    console.assert(streaming || !decoded, "decode: one run's output decoded twice", command[0])
    root.decoded = true
    var data
    try { data = JSON.parse(text) } catch (e) { root.failed(String(e)); root.retryStart(); return }
    root.parsed(data)
  }

  property StdioCollector whole: StdioCollector {
    waitForEnd: true
    onStreamFinished: {
      root.decode(text)
      root.runAgain()
    }
  }

  property SplitParser lines: SplitParser {
    onRead: function (line) { if (line) root.decode(line) }
  }

  property Process process: Process {
    id: proc
    command: root.command
    stdout: root.streaming ? root.lines : root.whole
    // the collector may finish just after the exit, so the check waits a moment for it; a run started through
    // `running` too starts undecoded
    onRunningChanged: {
      if (running) {
        root.lastRunMs = Date.now()
        root.decoded = false
        return
      }
      root.noOutput.restart()
      if (root.decoded) root.runAgain()
    }
    Component.onDestruction: running = false
  }

  property Timer poll: Timer {
    interval: Math.max(1, root.intervalMs)
    running: root.intervalMs > 0
    repeat: true
    triggeredOnStart: true
    // through minAgeMs: an interval change restarts the poll, and its start tick must not refetch fresh data
    onTriggered: root.refresh()
  }

  property Timer noOutput: Timer {
    interval: root.outputGraceMs
    onTriggered: {
      if (root.decoded || proc.running) return
      root.failed("no output")
      root.retryStart()
      root.runAgain()
    }
  }

  // a run still going reports for itself; dropping the retry here would end the backoff with the error on screen
  property Timer retryTimer: Timer {
    onTriggered: {
      if (proc.running) { restart(); return }
      root.retryCount++
      root.run()
    }
  }
}
