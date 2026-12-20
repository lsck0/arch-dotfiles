import Quickshell.Io

// a run's whole output, complete in onExited: quickshell ends both collectors before it emits exited
Process {
  readonly property string outText: outCollector.text
  readonly property string errText: errCollector.text

  stdout: StdioCollector { id: outCollector; waitForEnd: true }
  stderr: StdioCollector { id: errCollector; waitForEnd: true }
}
