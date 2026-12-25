pragma ComponentBehavior: Bound
import Quickshell
import Quickshell.Io
import QtQuick
import qs.Commons
import qs.Ui
import "ClipboardHistory.js" as ClipboardHistory

Item {
  id: root

  readonly property string pluginDir: Paths.plugin("clipboard")
  property bool opened: false
  property string filterText: ""
  property int selectedIndex: 0
  property bool cursorActive: false
  // the destructive key armed, "clear" (SHIFT+DEL) or "forget" (DEL): Y/ENTER runs it, any other key keeps
  readonly property string armedAction: destructiveArm.armed ? destructiveArm.target : ""
  // the selected file path ALT+ENTER found missing, named in the preview header until the selection moves
  property string openMissing: ""
  property var history: []
  // the last text saveHistory wrote: the watch fires on it too, and that load needs no parse
  property string savedText: ""

  // OpenPGP on the selected entry (gpg.nu); the plaintext lives only in gpgResult until close
  property string gpgMode: ""
  property var gpgKeys: []
  property var gpgPicked: ({})
  property int gpgKeyIndex: 0
  property var gpgResult: null
  property string gpgError: ""
  property string gpgText: ""
  // a picked key nobody certified needs a second ENTER: gpg then encrypts to it with --trust-model always
  property bool gpgUnverifiedArmed: false
  // every reset bumps the serial: a gpg run that finishes after the window closed or was reset is dropped
  property int gpgSerial: 0
  property int gpgRunSerial: -1
  // a gpg run longer than a moment likely waits on pinentry or a key touch: the overlay unmaps so that window shows
  property bool gpgHidden: false
  readonly property bool gpgBusy: gpgKeysProc.running || gpgEncryptProc.running || gpgDecryptProc.running
  readonly property string gpgHelper: root.pluginDir + "/gpg.nu"

  readonly property string historyPath: Paths.runtime + "/clipboard-history.json"
  readonly property string imagesDir: Paths.runtime + "/clipboard-images"
  readonly property int historyLimit: 500
  readonly property int displayLimit: 50
  readonly property int msPerHour: 3600000
  readonly property int maxAgeMs: Prefs.clipboardMaxAgeHours * msPerHour
  onMaxAgeMsChanged: root.expireHistory()
  // the startup sweep waits so the current-clipboard capture can land in history first
  readonly property int imageSweepDelayMs: 3000
  property bool imagesSwept: false

  readonly property int contentMargin: Style.spacing.panelPadding
  readonly property int rowHeight: Style.space(44)

  function open() {
    panel.screen = Util.focusedScreen()
    root.gpgReset()
    root.expireHistory()
    root.opened = true
    root.filterText = ""
    root.selectedIndex = 0
    root.cursorActive = true
    pointerGate.reset()
    root.rebuildDisplay()
    Qt.callLater(panel.focusKeys)
    console.assert(root.gpgResult === null, "open: an earlier plaintext is shown")
    console.assert(root.gpgMode === "", "open: the window opens in the middle of a gpg run", root.gpgMode)
    console.assert(root.selectedIndex === 0, "open: the cursor is on an old row", root.selectedIndex)
    console.assert(displayModel.count <= root.displayLimit, "open: more rows than the list shows", displayModel.count)
  }

  function close() {
    destructiveArm.disarm()
    root.gpgReset()
    root.opened = false
    console.assert(!destructiveArm.armed, "close: a clear or forget outlives the window", root.armedAction)
    console.assert(root.gpgText === "", "close: the text to encrypt outlives the window", root.gpgText.length)
    console.assert(root.gpgResult === null, "close: the plaintext outlives the window")
  }

  function gpgReset() {
    root.gpgSerial++
    gpgKeysProc.running = false
    gpgEncryptProc.running = false
    gpgDecryptProc.running = false
    root.gpgHidden = false
    root.gpgMode = ""
    root.gpgKeys = []
    root.gpgPicked = {}
    root.gpgResult = null
    root.gpgError = ""
    root.gpgText = ""
    root.gpgUnverifiedArmed = false
    console.assert(root.gpgRunSerial < root.gpgSerial, "gpgReset: a dropped run still counts", root.gpgRunSerial)
  }

  function rowAt(index) {
    console.assert(Number.isInteger(index), "rowAt: the index is no integer", index)
    return index >= 0 && index < displayModel.count ? displayModel.get(index) : null
  }

  function rowEntry(row) {
    console.assert(row.historyIndex >= 0, "rowEntry: a row without its entry", row.historyIndex)
    return root.history[row.historyIndex]
  }

  function selectedEntryText() {
    console.assert(root.selectedIndex < Math.max(1, displayModel.count), "selectedEntryText: past the last row", root.selectedIndex)
    var row = root.rowAt(root.selectedIndex)
    return row && row.entryType === "text" ? ClipboardHistory.fullText(root.rowEntry(row)) : ""
  }

  function gpgCurrent() {
    console.assert(root.gpgRunSerial <= root.gpgSerial, "gpgCurrent: a run from after the last reset", root.gpgRunSerial)
    return root.opened && root.gpgRunSerial === root.gpgSerial
  }

  function gpgFailed(step, error) {
    console.assert(["keys", "encrypt", "decrypt"].includes(step), "gpgFailed: no such step", step)
    if (!root.gpgCurrent()) return
    if (root.gpgShow()) root.gpgError = "gpg " + step + ": " + error
    console.assert(root.gpgError !== "" || !root.opened, "gpgFailed: the window hides why gpg failed", step)
  }

  // back on screen after gpg, unless another overlay opened meanwhile: that one stays
  function gpgShow() {
    console.assert(root.opened, "gpgShow: gpg's end opens a closed window")
    if (root.gpgHidden && Overlays.scrim !== null) {
      root.close()
      return false
    }
    root.gpgHidden = false
    return true
  }

  // release the keyboard and unmap while gpg runs, so pinentry is not drawn under the card
  function gpgRun(proc, argv, text) {
    console.assert(argv[0] === root.gpgHelper, "gpgRun: the text goes to another program", argv[0])
    console.assert(argv.indexOf(text) < 0, "gpgRun: the text is in argv, which every process reads", argv.length)
    console.assert(text !== "", "gpgRun: gpg gets nothing to work on")
    console.assert(root.gpgMode !== "", "gpgRun: gpg runs outside its window")
    console.assert(!!proc.process, "gpgRun: the runner has no process")
    if (root.gpgBusy) return
    root.gpgError = ""
    root.gpgRunSerial = root.gpgSerial
    proc.command = argv
    proc.process.stdinEnabled = true
    proc.run()
    proc.process.write(text)
    proc.process.stdinEnabled = false
    console.assert(root.gpgCurrent(), "gpgRun: the run's answer would be dropped", root.gpgRunSerial)
  }

  function startEncrypt() {
    var text = root.selectedEntryText()
    if (!text || root.gpgBusy) return
    root.gpgReset()
    console.assert(root.opened, "startEncrypt: an entry is encrypted with the window closed")
    console.assert(root.gpgKeys.length === 0, "startEncrypt: the last run's keys are still offered", root.gpgKeys.length)
    console.assert(Object.keys(root.gpgPicked).length === 0, "startEncrypt: a recipient is picked before the list shows")
    root.gpgText = text
    root.gpgMode = "encrypt"
    root.gpgRunSerial = root.gpgSerial
    gpgKeysProc.run()
  }

  function startDecrypt() {
    var text = root.selectedEntryText()
    if (!text) return
    root.gpgReset()
    console.assert(root.opened, "startDecrypt: an entry is decrypted with the window closed")
    console.assert(root.gpgText === "", "startDecrypt: a text to encrypt is still held", root.gpgText.length)
    root.gpgMode = "decrypt"
    root.gpgRun(gpgDecryptProc, [root.gpgHelper, "decrypt"], text)
    console.assert(root.gpgResult === null, "startDecrypt: an earlier plaintext is shown")
  }

  function gpgToggleKey(index) {
    console.assert(root.gpgMode === "encrypt", "gpgToggleKey: a recipient is picked with nothing to encrypt", root.gpgMode)
    const before = Object.keys(root.gpgPicked).length
    if (index < 0 || index >= root.gpgKeys.length) return
    var picked = Object.assign({}, root.gpgPicked)
    var fpr = root.gpgKeys[index].fpr
    console.assert(!!fpr, "gpgToggleKey: a key without its fingerprint", index)
    if (picked[fpr]) delete picked[fpr]
    else picked[fpr] = true
    root.gpgPicked = picked
    root.gpgUnverifiedArmed = false
    console.assert(Math.abs(Object.keys(root.gpgPicked).length - before) === 1, "gpgToggleKey: not exactly one key was switched", before)
  }

  function encryptPicked() {
    console.assert(root.gpgMode === "encrypt", "encryptPicked: there is nothing to encrypt", root.gpgMode)
    console.assert(root.gpgText !== "", "encryptPicked: the text to encrypt is gone")
    var to = Object.keys(root.gpgPicked)
    if (to.length === 0) { root.gpgError = "pick at least one recipient (space)"; return }
    var unverified = root.gpgKeys.filter(function (k) { return root.gpgPicked[k.fpr] && !k.valid })

    if (unverified.length > 0 && !root.gpgUnverifiedArmed) {
      root.gpgUnverifiedArmed = true
      root.gpgError = "not certified: " + unverified.map(function (k) { return k.uid }).join(", ")
        + "; check the fingerprint, ENTER again encrypts to it anyway"
      return
    }

    var flags = unverified.length > 0 ? ["--trust-unverified"] : []
    console.assert(unverified.length === 0 || root.gpgUnverifiedArmed, "encryptPicked: an uncertified key is used unasked", unverified.length)
    console.assert(to.every(fpr => /^[0-9A-Fa-f]+$/.test(fpr)), "encryptPicked: a recipient that is no fingerprint", to.length)
    root.gpgRun(gpgEncryptProc, [root.gpgHelper, "encrypt"].concat(flags).concat(to), root.gpgText)
  }

  function gpgKey(event) {
    console.assert(root.gpgMode !== "", "gpgKey: a list key goes to gpg's window", event.key)
    if (event.key === Qt.Key_Escape) { root.gpgReset(); return true }

    if (root.gpgMode === "decrypt") {
      const step = event.key === Qt.Key_Up ? -Style.row.list : event.key === Qt.Key_Down ? Style.row.list
        : event.key === Qt.Key_PageUp ? -plainList.height : event.key === Qt.Key_PageDown ? plainList.height : 0
      plainList.contentY = Math.max(0, Math.min(plainList.contentY + step, plainList.contentHeight - plainList.height))
      return true
    }

    if (root.gpgMode !== "encrypt" || root.gpgBusy) return true
    var n = root.gpgKeys.length
    if (event.key === Qt.Key_Up && n > 0) root.gpgKeyIndex = Math.max(0, root.gpgKeyIndex - 1)
    else if (event.key === Qt.Key_Down && n > 0) root.gpgKeyIndex = Math.min(n - 1, root.gpgKeyIndex + 1)
    else if (event.key === Qt.Key_Space) root.gpgToggleKey(root.gpgKeyIndex)
    else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.encryptPicked()

    return true
  }

  readonly property var signatureStates: ({
    good: "GOOD SIGNATURE", untrusted: "UNCERTIFIED KEY", bad: "BAD SIGNATURE", expired: "EXPIRED", revoked: "REVOKED KEY",
    unverified: "UNVERIFIED SIGNATURE"
  })

  function signatureLine(sig) {
    if (!sig) return ""
    console.assert(sig.state === "none" || sig.state in root.signatureStates, "signatureLine: a state gpg.nu does not print", sig.state)
    console.assert(typeof sig.fpr === "string", "signatureLine: a signature without its key", sig.state)
    var state = root.signatureStates[sig.state]
    return state ? state + "\n" + (sig.signer || "") + (sig.fpr ? "\n" + sig.fpr : "") : "NOT SIGNED"
  }

  function signatureColor(sig) {
    if (!sig) return Colors.menu.text
    console.assert(sig.state !== "good" || sig.fpr !== "", "signatureColor: a good signature of no key", sig.state)
    if (sig.state === "good") return Colors.okText
    if (sig.state === "untrusted" || sig.state === "expired") return Colors.warnText
    if (sig.state === "none") return Colors.menu.text
    return Colors.urgentText
  }

  function toggle() {
    const before = root.opened
    root.opened ? root.close() : root.open()
    console.assert(root.opened !== before, "toggle: the key changed nothing", before)
  }

  function loadHistory(raw) {
    const loaded = ClipboardHistory.parseHistory(raw)
    const stamped = ClipboardHistory.stampUnstamped(loaded, Date.now())
    root.history = loaded
    console.assert(root.history.length <= root.historyLimit, "loadHistory: the saved history is over its cap", root.history.length)
    if (stamped) root.saveHistory()
    if (root.opened) root.rebuildDisplay()
    root.expireHistory()
    console.assert(root.history.length <= loaded.length, "loadHistory: loading added an entry", root.history.length)
  }

  // timer-driven, so a copied secret leaves the list and its tmpfs file without the panel ever opening
  function expireHistory() {
    console.assert(root.maxAgeMs > 0, "expireHistory: every entry expires at once", root.maxAgeMs)
    const now = Date.now()
    const kept = ClipboardHistory.expireEntries(root.history, now, root.maxAgeMs)
    if (kept.length !== root.history.length) root.replaceHistory(kept)
    console.assert(root.history.length === kept.length, "expireHistory: an expired entry is still in the list", root.history.length)
    const due = ClipboardHistory.expiryDueMs(root.history, now, root.maxAgeMs)
    if (due < 0) { expiryTimer.stop(); return }
    // the timer's clock stops in suspend, the stamps are wall clock: look again within ten minutes
    expiryTimer.interval = Math.max(expiryTimer.intervalMinMs, Math.min(due, 600000))
    expiryTimer.restart()
    console.assert(expiryTimer.running, "expireHistory: the oldest entry never expires", due)
  }

  function saveHistory() {
    console.assert(root.history.length <= root.historyLimit, "saveHistory: an entry over the cap is not saved", root.history.length)
    root.savedText = JSON.stringify(root.history.slice(0, root.historyLimit)) + "\n"
    console.assert(root.savedText.indexOf("\n") === root.savedText.length - 1, "saveHistory: the history is not one line", root.savedText.length)
    historyFile.setText(root.savedText)
  }

  // the history limit and the age limit can push an image out
  function replaceHistory(next) {
    console.assert(next.length <= root.historyLimit, "replaceHistory: the history is over its cap", next.length)
    const before = root.imagePaths()
    root.history = next
    root.saveHistory()
    for (let i = 0; i < before.length; i++) root.dropImageFile(before[i])
    if (root.opened) root.rebuildDisplay()
    console.assert(!root.opened || displayModel.count <= root.history.length, "replaceHistory: the list shows a dropped entry", displayModel.count)
  }

  function addClipboardJson(line) {
    var normalized = ClipboardHistory.parseEntryJson(line)
    if (!normalized) return
    root.replaceHistory(ClipboardHistory.addEntry(root.history, normalized, root.historyLimit, Date.now()))
    root.expireHistory()
    console.assert(root.history.length > 0, "addClipboardJson: the new copy is not in the history")
    console.assert(ClipboardHistory.entryKey(root.history[0]) === ClipboardHistory.entryKey(normalized),
      "addClipboardJson: the new copy is not the first entry")
  }

  function imagePaths() {
    const paths = Array.from(new Set(root.history.filter(entry => entry.type === "image" && entry.path).map(entry => entry.path)))
    console.assert(paths.length <= root.history.length, "imagePaths: more images than entries", paths.length)
    console.assert(paths.every(path => path.charAt(0) === "/"), "imagePaths: an image path that is not absolute", paths.length)
    return paths
  }

  // an image file is shared only by identical captures (same sha256 path), so a dropped entry orphans its file
  function dropImageFile(path) {
    if (!path || root.imagePaths().indexOf(path) >= 0) return
    console.assert(path.indexOf(root.imagesDir + "/") === 0, "dropImageFile: the file is not one of the clipboard's", path)
    console.assert(path.indexOf("/../") < 0, "dropImageFile: the path leaves the images dir", path)
    Quickshell.execDetached(["rm", "-f", "--", path])
  }

  function sweepImageFiles() {
    console.assert(root.imagesDir.charAt(0) === "/", "sweepImageFiles: the images dir is not absolute", root.imagesDir)
    console.assert(root.imagesSwept, "sweepImageFiles: the sweep runs before the history is read, and takes every image")
    Quickshell.execDetached(["bash", "-c",
      'dir=$1; shift; shopt -s nullglob; declare -A keep; for p in "$@"; do keep[$p]=1; done; '
        + 'for f in "$dir"/*; do [ -n "${keep[$f]:-}" ] || rm -f -- "$f"; done',
      "clipboard-sweep", root.imagesDir].concat(root.imagePaths()))
  }

  // the entry DEL armed: a capture arriving before the answer moves the rows
  property var forgetTarget: null

  ConfirmArm {
    id: destructiveArm
    onConfirmed: function(action) {
      if (action === "clear") root.confirmClearHistory()
      else root.removeEntry(root.forgetTarget)
    }
  }

  function confirmClearHistory() {
    console.assert(root.armedAction === "", "confirmClearHistory: the next key would clear again", root.armedAction)
    root.replaceHistory([])
    root.cursorActive = false
    console.assert(displayModel.count === 0 || !root.opened, "confirmClearHistory: a cleared entry is still shown", displayModel.count)
  }

  function removeEntry(entry) {
    console.assert(!!entry, "removeEntry: no entry was armed")
    const index = root.history.indexOf(entry)
    if (index < 0) return

    var imagePath = entry.type === "image" ? entry.path : ""
    root.history = ClipboardHistory.removeEntryAt(root.history, index)
    console.assert(root.history.indexOf(entry) < 0, "removeEntry: the entry is still in the list", index)
    root.saveHistory()
    root.dropImageFile(imagePath)

    if (displayModel.count <= 1) {
      root.selectedIndex = 0
      root.cursorActive = false
    } else if (root.selectedIndex >= displayModel.count - 1) {
      root.selectedIndex = displayModel.count - 2
    }

    pointerGate.reset()
    root.rebuildDisplay()
    console.assert(root.selectedIndex < Math.max(1, displayModel.count), "removeEntry: past the last row", root.selectedIndex)
  }

  function forgetTextHash(hash) {
    console.assert(/^[0-9a-f]{32}$/.test(hash), "forgetTextHash: no md5", hash.length)
    var next = root.history.filter(function(entry) { return entry.type !== "text" || Qt.md5(entry.text) !== hash })
    console.assert(next.length >= root.history.length - 1, "forgetTextHash: more than the encrypted entry would go", next.length)
    if (next.length !== root.history.length) root.replaceHistory(next)
  }

  function rebuildDisplay() {
    var rows = ClipboardHistory.displayRows(root.history, root.filterText, root.displayLimit)
    displayModel.clear()
    for (const row of rows) displayModel.append(Object.assign(row, { previewImage: row.previewImage ? Util.fileUrl(row.previewImage) : "" }))
    console.assert(displayModel.count === rows.length, "rebuildDisplay: a row is missing from the list", displayModel.count)

    if (displayModel.count === 0) selectedIndex = 0
    else if (selectedIndex >= displayModel.count) selectedIndex = displayModel.count - 1
    else if (selectedIndex < 0) selectedIndex = 0

    console.assert(root.selectedIndex < Math.max(1, displayModel.count), "rebuildDisplay: past the last row", root.selectedIndex)
    Qt.callLater(function() {
      if (displayModel.count > 0) resultList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
    })
  }

  function select(delta) {
    console.assert(delta !== 0, "select: a step that goes nowhere")
    if (displayModel.count === 0) return
    root.selectAbsolute(!root.cursorActive ? (delta < 0 ? displayModel.count - 1 : 0) : resultList.cursor.step(root.selectedIndex, delta))
  }

  function selectAbsolute(index) {
    console.assert(Number.isInteger(index), "selectAbsolute: the index is no integer", index)
    if (displayModel.count === 0) return
    pointerGate.reset()
    root.cursorActive = true
    root.selectedIndex = Math.max(0, Math.min(index, displayModel.count - 1))
    resultList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
    console.assert(root.rowAt(root.selectedIndex) !== null, "selectAbsolute: the cursor is on no row", root.selectedIndex)
  }

  function setFilter(text) {
    console.assert(typeof text === "string", "setFilter: the search is no text", typeof text)
    root.filterText = text
    root.selectedIndex = 0
    root.cursorActive = true
    pointerGate.reset()
    root.rebuildDisplay()
    console.assert(root.selectedIndex === 0, "setFilter: the search does not start at its best row", root.selectedIndex)
  }

  function selectFromPointer(index, item, mouse) {
    console.assert(index >= 0, "selectFromPointer: before the first row", index)
    console.assert(index < displayModel.count, "selectFromPointer: past the last row", index)
    if (!pointerGate.moved(item, mouse) || root.armedAction) return
    root.cursorActive = true
    root.selectedIndex = index
  }

  function copyText(text, mime) {
    console.assert(text !== "", "copyText: an empty copy clears the clipboard")
    console.assert(!mime || mime.indexOf("/") > 0, "copyText: no mime type", mime)
    if (copyTextProc.running) return
    copyTextProc.command = mime ? ["wl-copy", "--type", mime] : ["wl-copy"]
    copyTextProc.stdinEnabled = true
    copyTextProc.running = true
    copyTextProc.write(text)
    copyTextProc.stdinEnabled = false
  }

  function copyRow(row, paste) {
    if (!row) return
    console.assert(["text", "file", "image"].includes(row.entryType), "copyRow: a row of no known type", row.entryType)
    console.assert(row.historyIndex < root.history.length, "copyRow: the row's entry is gone", row.historyIndex)
    var text = ClipboardHistory.copyText(root.rowEntry(row))
    console.assert(text === "" || row.entryType !== "image", "copyRow: an image is copied as text", text.length)
    root.close()
    if (row.entryType === "image") {
      Quickshell.execDetached(["bash", "-c", "wl-copy --type \"$1\" < \"$2\"", "--", String(row.mime), String(row.path)])
    } else if (text) {
      root.copyText(text, row.entryType === "file" ? row.mime : "")
    }
    if (paste) Quickshell.execDetached([root.pluginDir + "/paste.nu"])
    console.assert(!root.opened, "copyRow: the paste goes to the clipboard window")
  }

  Process {
    id: copyTextProc
    command: ["wl-copy"]
  }

  JsonProcess {
    id: gpgKeysProc
    command: [root.gpgHelper, "keys"]
    onParsed: function (data) {
      if (!root.gpgCurrent()) return
      root.gpgKeys = data.keys || []
      var picked = {}
      if (data.signer) picked[data.signer] = true
      root.gpgPicked = picked
      var own = root.gpgKeys.findIndex(function (k) { return k.fpr === data.signer })
      root.gpgKeyIndex = Math.max(0, own)
      if (root.gpgKeys.length === 0) root.gpgError = "no key to encrypt to"
    }
    onFailed: function (error) { root.gpgFailed("keys", error) }
  }

  // the armored message replaces the plaintext: onto the clipboard, the plaintext's history entry forgotten
  JsonProcess {
    id: gpgEncryptProc
    onParsed: function (data) {
      if (!root.gpgCurrent()) return
      if (!data.ok) { root.gpgError = data.error; root.gpgShow(); return }
      var plain = root.gpgText
      root.close()
      root.copyText(data.armored + "\n")
      root.forgetTextHash(Qt.md5(plain))
      Util.actionNotify("", "Encrypted and signed", "The armored message is on the clipboard")
    }
    onFailed: function (error) { root.gpgFailed("encrypt", error) }
  }

  JsonProcess {
    id: gpgDecryptProc
    // gpg.nu answers one JSON line: parsed per line, no collector keeps the plaintext after the window closes
    streaming: true
    onParsed: function (data) {
      if (!root.gpgCurrent() || !root.gpgShow()) return
      if (!data.ok) { root.gpgError = data.error; return }
      root.gpgResult = { plaintext: String(data.plaintext || "").replace(/\n+$/, ""), signature: data.signature }
    }
    onFailed: function (error) { root.gpgFailed("decrypt", error) }
  }

  // a captured image's file, else the row's text when it is a web link or an absolute path
  function openTarget(row) {
    if (!row) return ""
    return row.entryType === "image" ? row.path : ClipboardHistory.openTarget(ClipboardHistory.fullText(root.rowEntry(row)))
  }

  function openRow(row) {
    const target = root.openTarget(row)
    if (target === "" || openCheckProc.running) return
    console.assert(/^(\/|https?:\/\/)/.test(target), "openRow: neither a file nor a web link", target.length)
    if (target.startsWith("/")) {
      openCheckProc.target = target
      openCheckProc.running = true
    } else root.openLaunch(target)
  }

  function openLaunch(target) {
    console.assert(target.charAt(0) !== "-", "openLaunch: the target reads as a flag", target.length)
    console.assert(target.indexOf("\n") < 0, "openLaunch: the target is more than one line", target.length)
    root.close()
    Quickshell.execDetached(["uwsm-app", "--", "xdg-open", target])
    console.assert(!root.opened, "openLaunch: the window covers what it opened")
  }

  Process {
    id: openCheckProc
    property string target: ""
    command: ["test", "-e", target]
    onExited: function(code) {
      if (code === 0) root.openLaunch(target)
      else root.openMissing = target
    }
  }

  Timer {
    interval: 600
    running: gpgEncryptProc.running || gpgDecryptProc.running

    onTriggered: {
      root.gpgHidden = true
      Util.actionNotify("", "Waiting for gpg", "pinentry or a key touch; the clipboard window comes back after")
    }
  }

  // back from a pinentry: the card maps again and takes the keyboard
  onGpgHiddenChanged: if (!root.gpgHidden && root.opened) Qt.callLater(panel.focusKeys)

  Component.onCompleted: initProc.running = true

  Timer {
    id: imageSweepTimer
    interval: root.imageSweepDelayMs
    onTriggered: root.sweepImageFiles()
  }

  Timer {
    id: expiryTimer
    readonly property int intervalMinMs: 1000
    onTriggered: root.expireHistory()
  }

  ListModel { id: displayModel }

  PointerMoveGate {
    id: pointerGate
    referenceItem: panel.card
  }

  WatchedFile {
    id: historyFile
    path: root.historyPath
    atomicWrites: true

    onLoaded: {
      if (!root.imagesSwept) { root.imagesSwept = true; imageSweepTimer.start() }
      const raw = text()
      if (raw !== root.savedText) root.loadHistory(raw)
    }

    onLoadFailed: root.loadHistory("[]")
  }

  Process {
    id: initProc
    // only this tree's watchers: a test shell from another tree must not reap the live ones
    command: ["pkill", "-f", "wl-paste .*--watch " + (root.pluginDir + "/capture.nu").replace(/[.*+?^${}()|[\]\\]/g, "\\$&")]

    onExited: {
      currentProc.running = true
      textWatchProc.running = true
      imageWatchProc.running = true
    }
  }

  Process {
    id: currentProc
    command: [root.pluginDir + "/capture.nu"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.addClipboardJson(text)
    }
  }

  // a watcher that exits within watchStableMs of its start is failing: each retry waits longer, and the fifth in a row
  // logs once, so a broken wl-paste neither spins nor goes unnoticed
  readonly property var watchRetryDelaysMs: [1000, 2000, 5000, 15000, 60000]
  readonly property int watchStableMs: 10000
  readonly property int watchFailuresLogged: 5

  component ClipboardWatch: Process {
    id: watch
    required property string type
    property real startedMs: 0
    property int failures: 0
    property Timer retry: Timer { onTriggered: if (!watch.running) watch.running = true }

    command: ["setpriv", "--pdeathsig", "TERM", "wl-paste", "--type", type, "--watch", root.pluginDir + "/capture.nu", type]
    stdout: SplitParser { onRead: function(data) { root.addClipboardJson(data) } }
    onStarted: startedMs = Date.now()

    onExited: {
      const quick = startedMs === 0 || Date.now() - startedMs < root.watchStableMs
      startedMs = 0
      failures = quick ? failures + 1 : 0
      if (failures === root.watchFailuresLogged)
        console.warn("clipboard: wl-paste --watch for " + type + " keeps exiting at once, retrying with backoff")
      retry.interval = root.watchRetryDelaysMs[Math.min(Math.max(0, failures - 1), root.watchRetryDelaysMs.length - 1)]
      retry.restart()
    }
  }

  ClipboardWatch { id: textWatchProc; type: "text" }
  ClipboardWatch { id: imageWatchProc; type: "image/png" }

  IpcHandler {
    target: "clipboard"
    function toggle(): string { root.toggle(); return "ok" }
    function open(): string {
      root.open()
      console.assert(root.opened, "open: the caller hears ok for a closed window")
      return "ok"
    }
    function close(): string {
      root.close()
      console.assert(!root.opened, "close: the caller hears ok for an open window")
      return "ok"
    }
  }

  OverlayCard {
    id: panel
    open: root.opened && !root.gpgHidden
    name: "clipboard"
    title: "clipboard"
    suffix: "[" + displayModel.count + (displayModel.count < root.history.length ? "/" + root.history.length : "") + "]"
    prompt: true
    query: root.armedAction ? "" : root.filterText
    placeholderColor: root.armedAction ? Colors.warnText : Colors.textDim
    placeholder: root.armedAction === "clear" ? "clear history?" : root.armedAction === "forget" ? "forget entry?" : "search clipboard"
    hints: root.armedAction ? [["Y/ENTER", root.armedAction], ["N/ESC", "keep"]]
      : root.gpgMode === "encrypt" && root.gpgKeys.length > 0 ? [["^/v", "key"], ["SPACE", "pick"], ["ENTER", "encrypt"], ["ESC", "back"]]
      : root.gpgMode === "decrypt" && root.gpgResult ? [["^/v", "scroll"], ["ESC", "back"]]
      : root.gpgMode ? [["ESC", "back"]]
      : [["ENTER", "copy"], ["SHIFT+ENTER", "paste"]]
        .concat(root.openTarget(root.rowAt(root.selectedIndex)) ? [["ALT+ENTER", "open"]] : [])
        .concat([["DEL", "forget"], ["SHIFT+DEL", "clear"], ["CTRL+E", "encrypt"], ["CTRL+D", "decrypt"],
          ["ESC", root.filterText ? "clear" : "close"]])
    keyboard: !root.gpgBusy
    cardWidth: Style.space(700)
    onDismissed: root.close()

    onKeyPressed: function(event) {
      root.openMissing = ""
      if (root.armedAction) {
        destructiveArm.answer(event)
        event.accepted = true
        return
      }
      if (root.gpgMode !== "") {
        event.accepted = root.gpgKey(event)
        return
      }
      if (event.modifiers & Qt.ControlModifier) {
        if (event.key === Qt.Key_E) root.startEncrypt()
        else if (event.key === Qt.Key_D) root.startDecrypt()
        event.accepted = event.key === Qt.Key_E || event.key === Qt.Key_D
        if (event.accepted) return
      }
      if (event.key === Qt.Key_Delete) {
        const clear = (event.modifiers & Qt.ShiftModifier) !== 0
        const row = root.rowAt(root.selectedIndex)
        if (!event.isAutoRepeat && (clear ? root.history.length > 0 : row)) {
          root.forgetTarget = clear ? null : root.rowEntry(row)
          destructiveArm.arm(clear ? "clear" : "forget")
        }
        event.accepted = true
        return
      }
      event.accepted = listKeys.handle(event)
    }

    FilterListKeys {
      id: listKeys
      cursor: resultList.cursor
      index: root.selectedIndex
      filter: root.filterText
      onEscaped: root.filterText ? root.setFilter("") : root.close()
      onStepped: function (delta) { root.select(delta) }
      onJumped: function (index) { root.selectAbsolute(index) }
      onActivated: function (modifiers) {
        const row = root.rowAt(root.selectedIndex)
        if (modifiers & Qt.AltModifier) root.openRow(row)
        else root.copyRow(row, (modifiers & Qt.ShiftModifier) !== 0)
      }
      onFilterCleared: root.setFilter("")
      onFilterEdited: function (text) { root.setFilter(text) }
    }

    Item {
      anchors.fill: parent

      Row {
        anchors.fill: parent

        Item {
          width: parent.width / 2
          height: parent.height
          clip: true

          FadedList {
            id: resultList
            anchors.fill: parent
            anchors.rightMargin: root.contentMargin
            model: displayModel
            rowHeight: root.rowHeight

            delegate: CursorFill {
              id: rowDelegate
              required property int index
              required property string entryType
              required property string previewText
              required property string previewImage

              hasCursor: root.cursorActive && index === root.selectedIndex
              hovered: index === root.selectedIndex
              width: ListView.view.width
              height: root.rowHeight
              opacity: panel.boot.rowOpacity(index)

              Row {
                anchors.fill: parent
                anchors.leftMargin: Style.spacing.md
                anchors.rightMargin: Style.spacing.md
                anchors.topMargin: Style.spacing.sm
                anchors.bottomMargin: Style.spacing.sm
                spacing: Style.spacing.md

                CursorMark {
                  id: reticle
                  anchors.verticalCenter: parent.verticalCenter
                  shown: rowDelegate.hasCursor
                  horizontalAlignment: Text.AlignHCenter
                }

                Image {
                  visible: rowDelegate.previewImage.length > 0
                  width: visible ? parent.height : 0
                  height: parent.height
                  source: rowDelegate.previewImage
                  sourceSize.height: Math.ceil(parent.height * Screen.devicePixelRatio)
                  fillMode: Image.PreserveAspectFit
                  asynchronous: true
                }

                Label {
                  width: parent.width - reticle.width - parent.spacing - (rowDelegate.previewImage.length > 0 ? parent.height + parent.spacing : 0)
                  height: parent.height
                  text: rowDelegate.previewText
                  dim: rowDelegate.entryType === "image" || rowDelegate.entryType === "file"
                  highlighted: rowDelegate.index === root.selectedIndex
                  color: rowDelegate.hasCursor ? Colors.menu.selectedText : dim && !highlighted ? Colors.textDim : Colors.menu.text
                  elide: Text.ElideRight
                  verticalAlignment: Text.AlignVCenter
                  layer.enabled: rowDelegate.hasCursor && Style.fx.glow > 0
                  layer.effect: Glow {}
                }
              }

              HudFrame { shown: rowDelegate.hasCursor }

              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onPositionChanged: function(mouse) {
                  root.selectFromPointer(rowDelegate.index, rowDelegate, mouse)
                }
                onClicked: {
                  root.cursorActive = true
                  root.selectedIndex = rowDelegate.index
                  root.copyRow(root.rowAt(rowDelegate.index))
                }
              }
            }

            EmptyState {
              shown: displayModel.count === 0
              glyph: "\u{f014c}"
              glyphSize: Style.font.displayLarge
              text: root.filterText ? "> NO MATCH" : "> NO CLIPBOARD ENTRIES"
            }
          }
        }

        Item {
          width: parent.width / 2
          height: parent.height
          clip: true

          property var activeRow: root.rowAt(root.selectedIndex)

          PanelSectionHeader {
            id: previewLabel
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.leftMargin: root.contentMargin
            text: root.gpgMode === "encrypt" ? "encrypt to" : root.gpgMode === "decrypt" ? "decrypted" : "preview"
            suffix: root.openMissing ? ":: no such file" : ""
          }

          Label {
            visible: root.gpgMode === "" && parent.activeRow && !parent.activeRow.previewImage
            anchors.fill: parent
            anchors.leftMargin: root.contentMargin
            anchors.topMargin: previewLabel.height + Style.spacing.sm
            text: parent.activeRow ? parent.activeRow.paneText : ""
            color: Colors.menu.text
            wrapMode: Text.WrapAnywhere
            elide: Text.ElideRight
            verticalAlignment: Text.AlignTop
          }

          Image {
            visible: root.gpgMode === "" && parent.activeRow && parent.activeRow.previewImage
            anchors.fill: parent
            anchors.leftMargin: root.contentMargin
            anchors.topMargin: previewLabel.height + Style.spacing.sm
            source: parent.activeRow ? parent.activeRow.previewImage : ""
            sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
            fillMode: Image.PreserveAspectFit
            verticalAlignment: Image.AlignTop
            asynchronous: true
          }

          Column {
            visible: root.gpgMode !== ""
            anchors.fill: parent
            anchors.leftMargin: root.contentMargin
            anchors.topMargin: previewLabel.height + Style.spacing.sm
            spacing: Style.spacing.sm

            Label {
              width: parent.width
              visible: text !== ""
              text: root.gpgBusy ? "> WAITING FOR GPG" : root.gpgError
              color: root.gpgBusy ? Colors.menu.text : Colors.urgentText
              wrapMode: Text.Wrap
            }

            Label {
              width: parent.width
              visible: root.gpgMode === "decrypt" && root.gpgResult !== null
              text: root.gpgResult ? root.signatureLine(root.gpgResult.signature) : ""
              color: root.gpgResult ? root.signatureColor(root.gpgResult.signature) : Colors.menu.text
              font.bold: true
              wrapMode: Text.Wrap
            }

            // the plaintext is the list's one row, so it scrolls with the same bar and fade as every other list
            Item {
              width: parent.width
              height: parent.height - y
              visible: root.gpgMode === "decrypt" && root.gpgResult !== null

              FadedList {
                id: plainList
                anchors.fill: parent
                anchors.rightMargin: gutter
                model: root.gpgResult ? 1 : 0

                delegate: Label {
                  width: ListView.view.width
                  text: root.gpgResult ? root.gpgResult.plaintext : ""
                  color: Colors.menu.text
                  wrapMode: Text.WrapAnywhere
                  onTextChanged: plainList.positionViewAtBeginning()
                }
              }
            }

            Item {
              width: parent.width
              height: parent.height - y
              visible: root.gpgMode === "encrypt"

              FadedList {
                anchors.fill: parent
                anchors.rightMargin: gutter
                model: root.gpgKeys
                currentIndex: root.gpgKeyIndex
                onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)

                delegate: CursorFill {
                  id: keyRow
                  required property int index
                  required property var modelData
                  readonly property bool picked: root.gpgPicked[modelData.fpr] === true

                  hasCursor: index === root.gpgKeyIndex
                  width: ListView.view.width
                  height: keyText.implicitHeight + Style.spacing.sm * 2

                  Label {
                    id: keyText
                    anchors.fill: parent
                    anchors.margins: Style.spacing.sm
                    text: (keyRow.picked ? "[x] " : "[ ] ") + keyRow.modelData.uid + (keyRow.modelData.own ? "  (own)"
                      : keyRow.modelData.valid ? "" : "  (not certified)")
                      + "\n    " + keyRow.modelData.fpr
                    color: keyRow.hasCursor ? Colors.menu.selectedText : Colors.menu.text
                    caption: true
                    elide: Text.ElideRight
                  }

                  HudFrame { shown: keyRow.hasCursor }

                  MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                      root.gpgKeyIndex = keyRow.index
                      root.gpgToggleKey(keyRow.index)
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
