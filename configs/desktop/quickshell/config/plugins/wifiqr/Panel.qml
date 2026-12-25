pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell.Io
import qs.Commons
import qs.Ui
import "WifiQrModel.js" as WifiQrModel

Item {
  id: root

  property bool opened: false
  property string iface: ""
  property string ssid: ""
  property bool secured: false

  property var qrRows: []
  property int qrSize: 0
  property string error: ""
  property bool loading: false
  property bool expectedStop: false
  property bool pendingShow: false
  property string pendingIface: ""
  property string password: ""
  property bool passwordVisible: false
  property string passwordError: ""
  property bool pwExpectedStop: false

  readonly property bool showingQr: qrSize > 0 && !loading && error === ""
  onQrRowsChanged: qrModules.requestPaint()

  component CenterNote: Label {
    caption: true
    Layout.fillWidth: true
    horizontalAlignment: Text.AlignHCenter
  }

  function open(payload) {
    root.ssid = payload.ssid !== undefined ? String(payload.ssid) : ""
    generate(String(payload.iface || ""))
    root.opened = true

    Qt.callLater(function() {
      if (root.opened) panel.focusKeys()
    })
    console.assert(root.password === "", "open: another network's password is still held", root.password.length)
    console.assert(!root.passwordVisible, "open: the password shows unasked")
  }

  function close() {
    root.opened = false
    root.pendingShow = false

    if (qrProc.running) {
      root.expectedStop = true
      qrProc.running = false
    }

    root.reset()
    root.loading = false
    root.ssid = ""
    console.assert(root.password === "", "close: the password outlives the panel", root.password.length)
    console.assert(!root.showingQr, "close: the code outlives the panel", root.qrSize)
    console.assert(!qrProc.running || root.expectedStop, "close: a stopped run would still show its code")
  }

  // drops the shown code and password; a running password read is stopped, its answer ignored
  function reset() {
    if (pwProc.running) {
      root.pwExpectedStop = true
      pwProc.running = false
    }

    root.qrSize = 0
    root.qrRows = []
    root.error = ""
    root.iface = ""
    root.secured = false
    root.password = ""
    root.passwordVisible = false
    root.passwordError = ""
    console.assert(!pwProc.running || root.pwExpectedStop, "reset: a password still being read would be kept")
    console.assert(!root.showingQr, "reset: the last code is still shown", root.qrSize)
  }

  function generate(requestedIface) {
    console.assert(requestedIface.charAt(0) !== "-", "generate: the interface reads as a flag", requestedIface)
    if (qrProc.running) {
      pendingShow = true
      pendingIface = requestedIface
      if (!expectedStop) {
        expectedStop = true
        qrProc.running = false
      }
      return
    }

    reset()
    console.assert(!pendingShow, "generate: an earlier request is still waiting", pendingIface)
    loading = true
    expectedStop = false

    qrProc.command = [Paths.script("network-qr.nu"), "--meta"].concat(requestedIface ? [requestedIface] : [])
    qrProc.running = true
  }

  function updateQr(raw) {
    console.assert(!expectedStop, "updateQr: the output of a stopped run is shown")
    var parsed = WifiQrModel.parseQrOutput(raw)

    qrRows = parsed.matrix.rows
    qrSize = parsed.matrix.size

    if (parsed.meta.ssid !== "") ssid = parsed.meta.ssid
    if (parsed.meta.iface !== "") iface = parsed.meta.iface
    secured = parsed.meta.security !== "" && parsed.meta.security !== "nopass"
    if (qrSize > 0) error = ""
    console.assert(qrRows.length === qrSize, "updateQr: a row of the code is missing", qrSize)
    console.assert(qrRows.every(row => row.length === qrSize), "updateQr: the code is not square", qrSize)
  }

  function passwordKey() {
    console.assert(!root.passwordVisible || root.password !== "", "passwordKey: an empty password shows")
    if (root.showingQr && root.secured) root.togglePassword()
  }

  function togglePassword() {
    if (passwordVisible) { passwordVisible = false; return }
    if (password !== "") { passwordVisible = true; return }
    if (pwProc.running || !iface) return

    console.assert(secured, "togglePassword: an open network has no password")
    passwordError = ""
    pwExpectedStop = false
    pwProc.command = [Paths.script("network-qr.nu"), "--password", iface]
    pwProc.running = true
  }

  Process {
    id: qrProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (!root.expectedStop) root.updateQr(text)
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (!root.expectedStop) root.error = String(text || "").trim()
    }
    onExited: function(exitCode) {
      root.loading = false

      if (root.pendingShow) {
        root.pendingShow = false
        Qt.callLater(function() { root.generate(root.pendingIface) })
        return
      }

      if (root.expectedStop) return
      if (exitCode !== 0 || root.qrSize === 0) {
        root.qrSize = 0
        root.qrRows = []
        if (root.error === "") root.error = "> QR CODE FAILED"
      }
    }
  }

  Process {
    id: pwProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (root.opened && !root.pwExpectedStop) root.password = String(text || "").trim()
    }
    onExited: function(exitCode) {
      if (root.pwExpectedStop) return
      if (!root.opened) return
      if (exitCode === 0 && root.password !== "") root.passwordVisible = true
      else root.passwordError = "> PASSWORD READ FAILED"
    }
  }

  OverlayCard {
    id: panel
    open: root.opened
    name: "wifiqr"
    title: "wi-fi"
    suffix: root.ssid
    hints: (root.showingQr && root.secured ? [["ENTER", root.passwordVisible ? "hide password" : "show password"]] : [])
      .concat([["ESC", "close"]])
    scanlines: false
    cardWidth: Math.max(qrContent.implicitWidth, Style.space(280)) + chromeWidth
    cardHeight: qrContent.implicitHeight + chromeHeight
    onDismissed: root.close()

    onKeyPressed: function(event) {
      if (event.key === Qt.Key_Escape) root.close()
      else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) root.passwordKey()
      else return
      event.accepted = true
    }

    ColumnLayout {
      id: qrContent
      anchors.centerIn: parent
      spacing: Style.spacing.lg

      Rectangle {
        id: qrCanvas
        readonly property int moduleSize: root.qrSize > 0
          ? Math.max(4, Math.floor(Style.space(240) / root.qrSize))
          : 0

        visible: root.showingQr
        implicitWidth: root.qrSize * moduleSize
        implicitHeight: implicitWidth
        // fixed dark on light, not theme tokens: scanners need that contrast whatever the palette
        color: "white"
        Layout.alignment: Qt.AlignHCenter

        // one painted matrix, not an item per module: a WPA payload is about 40 modules a side
        Canvas {
          id: qrModules
          anchors.fill: parent
          antialiasing: false

          onPaint: {
            const context = getContext("2d")
            const moduleSize = qrCanvas.moduleSize
            context.reset()
            context.fillStyle = "#111111"
            for (let row = 0; row < root.qrRows.length; row++) {
              for (let column = 0; column < root.qrRows[row].length; column++) {
                if (root.qrRows[row].charAt(column) === "1") context.fillRect(column * moduleSize, row * moduleSize, moduleSize, moduleSize)
              }
            }
          }

          onWidthChanged: requestPaint()
          onVisibleChanged: if (visible) requestPaint()
        }
      }

      CenterNote {
        visible: root.loading
        text: "> GENERATING"
        color: Colors.textDim
      }

      CenterNote {
        visible: root.error !== ""
        text: root.error
        color: Colors.urgentText
        wrapMode: Text.Wrap
        Layout.maximumWidth: Style.space(320)
      }

      CenterNote {
        visible: root.showingQr && root.secured
        text: root.passwordError !== "" ? root.passwordError
          : root.passwordVisible ? root.password
          : ":: SHOW PASSWORD"
        color: root.passwordError !== "" ? Colors.urgentText : root.passwordVisible ? Colors.menu.text : Colors.textDim
        wrapMode: Text.WrapAnywhere
        Layout.maximumWidth: Style.space(320)

        MouseArea {
          anchors.fill: parent
          cursorShape: Qt.PointingHandCursor
          onClicked: root.togglePassword()
        }
      }
    }
  }
}
