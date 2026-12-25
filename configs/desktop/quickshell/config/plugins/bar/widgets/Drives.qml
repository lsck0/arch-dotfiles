pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import qs.Commons
import qs.Ui

// removable drives via drives.nu (lsblk, udisksctl), hidden while none is plugged in; `udisksctl monitor` refreshes
BarWidget {
  id: root

  moduleName: "drives"
  barPriority: 30
  hoverPanel: true
  hoverFill: true
  hoverCursor: Qt.ArrowCursor

  // drives.nu list: the drives with their volumes; a failed refresh keeps the last list
  property var drives: []
  property string listError: ""
  property real listUpdatedMs: 0

  // one udisks action at a time; its failure stays beside the volume or drive it was for until that one succeeds
  property string actionDevice: ""
  readonly property string busyDevice: actionProc.running ? actionDevice : ""
  property var actionErrors: ({})
  function actionError(device) {
    console.assert(typeof device === "string", "actionError: takes a device's path, not", device)
    console.assert(Util.isPlainObject(actionErrors), "actionError: the errors are no map", actionErrors)
    return actionErrors[device] || ""
  }

  visible: drives.length > 0
  implicitWidth: trigger.implicitWidth + Style.bar.itemPaddingX * 2

  function refresh() {
    console.assert(Util.isList(root.drives), "refresh: the last list is none", root.drives)
    console.assert(listProc.command.length === 2, "refresh: drives.nu takes one verb", listProc.command)
    listProc.run()
  }

  // the locked volume whose passphrase line is open, one at a time
  property string unlockDevice: ""

  // drives.nu mount|unmount|unlock <volume>, eject <drive>; input goes to its stdin, unlock's passphrase
  function act(verb, device, input) {
    console.assert(["mount", "unmount", "unlock", "eject"].includes(verb), "act: no verb of drives.nu", verb)
    console.assert(!!device, "act: no device to", verb)
    console.assert((input !== undefined) === (verb === "unlock"), "act: only unlock reads a passphrase", verb, device)
    if (actionProc.running) return
    actionDevice = device
    actionErrors = Util.mapWithout(actionErrors, device)
    actionProc.command = [Paths.barWidget("drives.nu"), verb, device]
    actionProc.stdinEnabled = input !== undefined
    actionProc.running = true
    if (input === undefined) return
    actionProc.write(input + "\n")
    actionProc.stdinEnabled = false
  }

  function unlock(device, passphrase) {
    console.assert(!!device, "unlock: no device")
    console.assert(typeof passphrase === "string", "unlock: the passphrase is no text", device)
    if (passphrase === "") return
    unlockDevice = ""
    act("unlock", device, passphrase)
  }

  function openInFileManager(mountpoint) {
    console.assert(mountpoint !== "", "openInFileManager: a volume that is not mounted")
    console.assert(mountpoint.startsWith("/"), "openInFileManager: no path", mountpoint)
    closePanel()
    Quickshell.execDetached(["uwsm-app", "--", "xdg-open", mountpoint])
  }

  function volumeTitle(volume) {
    console.assert(!!volume, "volumeTitle: no volume")
    console.assert(volume.label !== undefined, "volumeTitle: drives.nu left the label out", volume.name)
    return volume.label !== "" ? volume.label : volume.name
  }

  function volumeUsage(volume) {
    console.assert(volume.mountpoint !== undefined, "volumeUsage: drives.nu left the mountpoint out", volume.name)
    if (volume.mountpoint === "" || !volume.fsSizeBytes) return Util.bytes(volume.sizeBytes)
    console.assert(volume.fsSizeBytes > 0, "volumeUsage: a filesystem of no size", volume.name)
    return Util.bytesOf(volume.usedBytes, volume.fsSizeBytes) + " :: " + Math.round(volume.usedBytes / volume.fsSizeBytes * 100) + "%"
  }

  function volumeNote(volume) {
    console.assert(volume.locked !== undefined, "volumeNote: drives.nu left the lock out", volume.name)
    if (volume.locked) return "locked"
    console.assert(volume.fstype !== undefined, "volumeNote: drives.nu left the filesystem out", volume.name)
    return volume.fstype + (volume.readOnly ? " :: ro" : "")
  }

  JsonProcess {
    id: listProc
    command: [Paths.barWidget("drives.nu"), "list"]
    onParsed: function (data) {
      if (!Util.isList(data)) {
        root.listError = "bad json"
        return
      }
      root.drives = data
      root.listError = ""
      root.listUpdatedMs = Date.now()
    }
    onFailed: root.listError = "bad json"
  }

  Component.onCompleted: refresh()

  CollectedProcess {
    id: actionProc
    onExited: function (exitCode) {
      if (exitCode !== 0) {
        let text = actionProc.errText.trim()
        root.actionErrors = Util.mapSet(root.actionErrors, root.actionDevice, text !== "" ? text : "failed (" + exitCode + ")")
      }
      root.refresh()
    }
  }

  EventWatcher {
    command: ["udisksctl", "monitor"]
    onFired: root.refresh()
  }

  BarTrigger {
    id: trigger
    glyph: "\u{f129a}"

    Label {
      anchors.verticalCenter: parent.verticalCenter
      visible: root.drives.length > 1
      text: String(root.drives.length)
      color: Colors.bar.text
      caption: true
    }

    DataState {
      anchors.verticalCenter: parent.verticalCenter
      loading: listProc.running
      error: root.listError
      updatedMs: root.listUpdatedMs
    }
  }

  HoverPanel {
    id: panel
    anchorWidget: root
    // usage moves while files copy, which udisks does not report
    onOpened: root.refresh()
    title: "Drives"
    implicitWidth: Style.panelWidth.normal

    Column {
      id: content
      width: parent.width
      spacing: Style.spacing.xs

      Repeater {
        model: root.drives
        delegate: Column {
          id: drive
          required property var modelData
          required property int index
          width: content.width
          spacing: Style.spacing.xs

          PanelSeparator { visible: drive.index > 0 }
          PanelSectionHeader {
            // the device picks its model name: plain text
            width: parent.width
            elide: Text.ElideRight
            text: drive.modelData.name
            suffix: Util.bytes(drive.modelData.sizeBytes)
              + (drive.modelData.transport !== "" ? " :: " + drive.modelData.transport : "")
          }

          Repeater {
            model: drive.modelData.volumes
            delegate: Column {
              id: volume
              required property var modelData
              readonly property bool mounted: modelData.mountpoint !== ""
              readonly property bool busy: root.busyDevice === modelData.path
              width: drive.width
              spacing: Style.spacing.xxs

              StatRow {
                label: root.volumeTitle(volume.modelData)
                upper: false
                value: root.volumeUsage(volume.modelData)
                note: root.volumeNote(volume.modelData)
              }
              StatRow {
                visible: volume.mounted
                label: "Open"
                value: volume.modelData.mountpoint
                valueElide: Text.ElideLeft
                clickable: true
                onActivated: root.openInFileManager(volume.modelData.mountpoint)
              }
              DriveButton {
                visible: !volume.modelData.locked
                text: volume.busy ? (volume.mounted ? "Unmounting" : "Mounting") : (volume.mounted ? "Unmount" : "Mount")
                onClicked: root.act(volume.mounted ? "unmount" : "mount", volume.modelData.path)
              }
              DriveButton {
                visible: volume.modelData.locked && root.unlockDevice !== volume.modelData.path
                text: volume.busy ? "Unlocking" : "Unlock"
                onClicked: {
                  root.unlockDevice = volume.modelData.path
                  Qt.callLater(passphraseInput.forceActiveFocus)
                }
              }
              Row {
                visible: volume.modelData.locked && root.unlockDevice === volume.modelData.path
                width: parent.width
                spacing: Style.spacing.xs

                TextField {
                  id: passphraseInput
                  width: parent.width - unlockButton.width - parent.spacing
                  password: true
                  placeholderText: "passphrase"
                  onAccepted: submit()
                  Keys.onEscapePressed: { text = ""; root.unlockDevice = "" }
                  function submit() {
                    console.assert(!!volume.modelData.path, "submit: no device to unlock")
                    root.unlock(volume.modelData.path, text)
                    text = ""
                    console.assert(text === "", "submit: the passphrase stays in the field")
                  }
                }
                DriveButton {
                  id: unlockButton
                  anchors.verticalCenter: parent.verticalCenter
                  text: "Unlock"
                  onClicked: passphraseInput.submit()
                }
              }
              ActionError { device: volume.modelData.path }
            }
          }

          Label {
            visible: drive.modelData.volumes.length === 0
            text: "> NO FILESYSTEM"
            dim: true
            caption: true
          }

          DriveButton {
            visible: drive.modelData.canPowerOff
            text: root.busyDevice === drive.modelData.path ? "Ejecting" : "Eject"
            onClicked: root.act("eject", drive.modelData.path)
          }
          ActionError { device: drive.modelData.path }
        }
      }
    }
  }

  component DriveButton: Button {
    variant: "action"
    focusable: true
    enabled: !actionProc.running
  }

  component ActionError: Label {
    property string device: ""
    visible: text !== ""
    width: parent.width
    wrapMode: Text.Wrap
    text: root.actionError(device)
    color: Colors.urgentText
    caption: true
  }
}
