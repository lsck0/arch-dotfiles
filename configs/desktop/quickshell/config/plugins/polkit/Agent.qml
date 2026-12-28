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
      console.assert(root.flow !== null, "onIsResponseRequiredChanged: a prompt without its request")
      Qt.callLater(root.focusInput)
    }

    function onFailedChanged() {
      console.assert(root.flow !== null, "onFailedChanged: a failure without its request")
      console.assert(!root.flow.failed || !root.flow.isSuccessful, "onFailedChanged: a failed request counts as passed")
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
    console.assert(!root.responseRequired || root.opened, "focusInput: pam waits on a prompt nobody sees")
    console.assert(!root.responseRequired || !root.flow.isCancelled, "focusInput: a cancelled request takes the keyboard")
    if (root.responseRequired) {
      password.text = ""
      console.assert(password.text === "", "focusInput: an earlier answer is still in the field", password.text.length)
      password.forceActiveFocus()
    } else {
      panel.focusKeys()
    }
  }

  function submit() {
    if (!root.flow || !root.flow.isResponseRequired) return
    console.assert(root.opened, "submit: an answer to a prompt nobody sees")
    console.assert(!root.flow.isCompleted, "submit: an answer to a finished request")
    console.assert(password.password === !root.flow.responseVisible, "submit: a secret answer is typed in clear")
    root.flow.submit(password.text)
    password.text = ""
    console.assert(password.text === "", "submit: the secret stays in the field", password.text.length)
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
    modal: true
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
        text: root.flow ? root.flow.supplementaryMessage || (root.flow.failed ? "Authentication failed"
          : !root.responseRequired ? "Touch the key or the fingerprint reader" : "") : ""
        color: root.flow && (root.flow.supplementaryIsError || root.flow.failed) ? Colors.urgentText : Colors.accentText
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
