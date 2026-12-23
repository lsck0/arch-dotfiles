pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell.Services.Polkit
import qs.Commons
import qs.Ui

// The session's polkit agent as a layer surface: a window agent's prompt sits under every layer, behind open panels.
Item {
  id: root

  property var shell: null

  readonly property var flow: agent.flow // qmllint disable unresolved-type
  readonly property bool opened: agent.isActive && flow !== null
  // false while pam waits on a key touch or a finger: nothing to type, nothing to submit
  readonly property bool responseRequired: flow !== null && flow.isResponseRequired

  PolkitAgent { id: agent }

  // pam_u2f asks for a touch with no response, so the prompt only shows when pam wants one
  Connections {
    target: root.flow

    function onIsResponseRequiredChanged() {
      Qt.callLater(root.focusInput)
    }

    function onFailedChanged() {
      if (root.flow.failed) authShake.play()
    }
  }

  // a cancelled or finished prompt drops what was typed, so no secret outlives it in the field
  onOpenedChanged: {
    if (opened) Qt.callLater(root.focusInput)
    else password.text = ""
  }

  // the field while pam wants a response, else the key catcher, so Esc still cancels during a touch
  function focusInput() {
    if (root.responseRequired) {
      password.text = ""
      password.forceActiveFocus()
    } else {
      panel.focusKeys()
    }
  }

  function submit() {
    if (!root.flow || !root.flow.isResponseRequired) return
    root.flow.submit(password.text)
    password.text = ""
  }

  function cancel() {
    if (root.flow) root.flow.cancelAuthenticationRequest()
  }

  OverlayCard {
    id: panel
    open: root.opened
    name: "polkit"
    title: "authenticate"
    hints: (root.responseRequired ? [["ENTER", "submit"]] : []).concat([["ESC", "cancel"]])
    scanlines: false
    // a password a panel's own run asks for (a dot set from settings) must not close that panel
    stacked: true
    cardWidth: Style.space(480)
    cardHeight: authBody.implicitHeight + chromeHeight
    onDismissed: root.cancel()
    // what was typed stays: only the focus moves back into the field
    onRestacked: if (root.responseRequired) password.forceActiveFocus()

    onKeyPressed: function(event) {
      if (event.key !== Qt.Key_Escape) return
      root.cancel()
      event.accepted = true
    }

    ColumnLayout {
      id: authBody
      width: parent.width
      spacing: Style.spacing.md
      transform: Shake { id: authShake }

      Label {
        Layout.fillWidth: true
        text: root.flow ? root.flow.message : ""
        color: Colors.menu.text
        wrapMode: Text.WordWrap
      }

      Label {
        Layout.fillWidth: true
        text: root.flow ? root.flow.actionId : ""
        dim: true
        caption: true
        elide: Text.ElideMiddle
      }

      Label {
        Layout.fillWidth: true
        visible: text !== ""
        text: root.flow ? root.flow.supplementaryMessage || (root.flow.failed ? "> AUTHENTICATION FAILED"
          : !root.responseRequired ? "> WAITING FOR TOUCH" : "") : ""
        color: root.flow && (root.flow.supplementaryIsError || root.flow.failed) ? Colors.urgentText : Colors.textDim
        caption: true
        wrapMode: Text.WordWrap
      }

      TextField {
        id: password
        Layout.fillWidth: true
        visible: root.responseRequired
        password: root.flow !== null && !root.flow.responseVisible
        placeholderText: root.flow ? root.flow.inputPrompt : ""
        Keys.onReturnPressed: root.submit()
        Keys.onEnterPressed: root.submit()
        Keys.onEscapePressed: root.cancel()
      }
    }
  }
}
