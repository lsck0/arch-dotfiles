pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Widgets
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "discord"
  barPriority: 25
  hoverPanel: true
  hoverFill: true

  // the voice state a client's bridge writes: discord's BetterDiscord plugin here, fluxer-voice.nu for Fluxer.qml
  property string statePath: Paths.runtimeDir + "/quickshell-discord-voice.json"
  // mute, deafen and leave go through DiscordControl's command file; a client without one shows no buttons
  property bool controllable: true

  readonly property int avatarSize: Style.space(22)
  readonly property int ringWidth: Math.max(1, Style.space(2))
  readonly property color avatarBacking: Util.alpha(Colors.menu.text, 0.12)

  property bool inVoice: false
  property string channelName: ""
  property string guildName: ""
  property bool selfMute: false
  property bool selfDeaf: false
  property var participants: []
  // the repeaters follow the ids, so a speaking change rebinds the rows instead of making them anew
  readonly property var participantIds: participants.map(p => String(p.id))

  readonly property var participantById: {
    var byId = {}
    for (const p of participants) byId[String(p.id)] = withFlags(p)
    return byId
  }

  // the voice file leaves out a flag that is off; a bool binding on a missing one warns
  readonly property var flagKeys: ["speaking", "selfDeaf", "deaf", "selfMute", "mute", "video", "streaming"]
  function withFlags(p) {
    console.assert(!!p, "withFlags: no participant")
    const out = Object.assign({}, p)
    for (const key of flagKeys) out[key] = p[key] === true
    console.assert(Object.keys(out).length >= flagKeys.length, "withFlags: a flag is left out", out)
    return out
  }

  readonly property int avatarCountMax: 5

  readonly property int staleAfterMs: 50000
  property bool stale: false
  readonly property bool live: inVoice && !stale

  visible: live

  implicitWidth: trigger.implicitWidth + Style.bar.itemPaddingX * 2

  Timer {
    id: staleTimer
    onTriggered: root.stale = true
  }

  function armStale(updatedAt) {
    console.assert(!isNaN(updatedAt), "armStale: no time", updatedAt)
    staleTimer.stop()

    if (updatedAt <= 0) {
      stale = false
      return
    }

    var leftMs = staleAfterMs - (Date.now() - updatedAt)
    stale = leftMs <= 0
    if (stale) return
    console.assert(leftMs > 0, "armStale: goes stale in the past", leftMs)
    staleTimer.interval = leftMs
    staleTimer.start()
  }

  readonly property int speakingCount: participants.filter(p => p.speaking).length

  function apply(text) {
    console.assert(typeof text === "string", "apply: takes the state file's text, not", text)
    var d = Util.parseObject(text)
    root.inVoice = d.inVoice === true
    root.armStale(Number(d.updatedAt) || 0)

    if (!root.inVoice) {
      root.participants = []
      return
    }

    console.assert(root.inVoice, "apply: a channel outside a call")
    root.channelName = String(d.channel || "")
    root.guildName = String(d.guild || "")
    root.selfMute = d.selfMute === true
    root.selfDeaf = d.selfDeaf === true
    root.participants = Array.isArray(d.participants) ? d.participants : []
  }

  WatchedFile {
    path: root.statePath
    onLoaded: root.apply(text())
    onLoadFailed: root.inVoice = false
  }

  Row {
    id: trigger
    anchors.centerIn: parent
    spacing: Style.spacing.sm

    Repeater {
      model: ScriptModel { values: root.participantIds }

      delegate: Item {
        id: chip
        required property string modelData
        required property int index
        readonly property var person: root.participantById[modelData] || root.withFlags({})
        anchors.verticalCenter: parent.verticalCenter
        visible: index < root.avatarCountMax
        width: root.avatarSize
        height: root.avatarSize

        readonly property bool silenced:
          person.selfDeaf || person.deaf || person.selfMute || person.mute

        Ring {
          anchors.centerIn: parent
          width: parent.width + root.ringWidth * 2
          border.width: root.ringWidth
          border.color: chip.person.speaking && !chip.silenced
            ? Colors.ok
            : Util.alpha(Colors.menu.text, chip.silenced ? 0.12 : 0.22)
          layer.enabled: Style.fx.glow > 0 && chip.person.speaking && !chip.silenced
          layer.effect: Glow { shadowColor: Colors.ok }
        }

        Avatar {
          id: chipAvatar
          anchors.fill: parent
          person: chip.person
          imageOpacity: chip.silenced ? Style.emphasis.faint : 1

          Label {
            anchors.centerIn: parent
            visible: !chipAvatar.loaded
            text: String(chip.person.name || "?").charAt(0).toUpperCase()
            dim: true
            font.pixelSize: Math.round(root.avatarSize * 0.5)
            font.bold: true
          }
        }

        Rectangle {
          // red is a mute the server set; one's own is a plain state
          readonly property color tint: chip.person.mute || chip.person.deaf ? Colors.urgentText : Colors.textDim

          visible: chip.silenced
          anchors.right: parent.right
          anchors.bottom: parent.bottom
          anchors.rightMargin: -root.ringWidth
          anchors.bottomMargin: -root.ringWidth
          width: 2 * Math.round(root.avatarSize * 0.58 / 2)
          height: width
          color: Colors.background
          border.width: root.ringWidth
          border.color: Util.alpha(tint, 0.55)

          OpticalGlyph {
            anchors.centerIn: parent
            text: (chip.person.selfDeaf || chip.person.deaf)
              ? "\u{f0581}"    // md-volume_off
              : "\u{f036d}"    // md-microphone_off
            color: parent.tint
            fontSize: Math.max(Style.font.captionFloor, Math.round(parent.width * 0.72))
          }
        }
      }
    }

    Label {
      anchors.verticalCenter: parent.verticalCenter
      visible: root.participants.length > root.avatarCountMax
      text: "+" + (root.participants.length - root.avatarCountMax)
      dim: true
      caption: true
    }
  }

  component VoiceButton: ActionButton {
    foreground: danger ? Colors.urgentText : Colors.menu.text
  }

  // a child sits over the image: the bar chip puts the initial there until the image loads
  component Avatar: ClippingRectangle {
    id: avatar
    property var person: ({})
    property real imageOpacity: 1
    readonly property bool loaded: avatarImage.status === Image.Ready

    color: root.avatarBacking

    Image {
      id: avatarImage
      anchors.fill: parent
      source: avatar.person.avatar || ""
      sourceSize.width: Math.ceil(width * 2 * Screen.devicePixelRatio)
      sourceSize.height: Math.ceil(height * 2 * Screen.devicePixelRatio)
      fillMode: Image.PreserveAspectCrop
      asynchronous: true
      cache: true
      smooth: true
      mipmap: true
      visible: avatar.loaded
      opacity: avatar.imageOpacity
      Behavior on opacity {
        NumberAnimation { duration: Style.motion.base; easing.type: Easing.BezierSpline; easing.bezierCurve: Style.motion.enter }
      }
    }
  }

  component Ring: Rectangle {
    height: width
    color: "transparent"
    Behavior on border.color {
      ColorAnimation { duration: Style.motion.base; easing.type: Easing.BezierSpline; easing.bezierCurve: Style.motion.enter }
    }
  }

  component StatusIcon: Label {
    icon: true
    caption: true
  }

  HoverPanel {
    anchorWidget: root
    title: "Voice"
    implicitWidth: Style.panelWidth.narrow

    Column {
      id: content
      width: parent.width
      spacing: Style.spacing.sm

      Item {
        width: parent.width
        implicitHeight: Math.max(voiceHero.implicitHeight, voiceMeta.implicitHeight)
        height: implicitHeight

        Hero {
          id: voiceHero
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          value: String(root.participants.length)
          unit: "in call"
        }

        Column {
          id: voiceMeta
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          width: parent.width * 0.56
          spacing: Style.spacing.xxs

          Label {
            width: parent.width
            horizontalAlignment: Text.AlignRight
            text: root.guildName
              ? root.guildName + " :: " + root.channelName
              : (root.channelName || "Voice call")
            color: Colors.menu.text
            caption: true
            elide: Text.ElideRight
          }

          Label {
            width: parent.width
            horizontalAlignment: Text.AlignRight
            visible: root.speakingCount > 0
            text: root.speakingCount + " speaking"
            color: Colors.textFor(Colors.ok)
            caption: true
            font.capitalization: Font.AllUppercase
            font.letterSpacing: Style.labelTracking
          }
        }
      }

      PanelSeparator { visible: root.controllable }

      Row {
        visible: root.controllable
        width: parent.width
        spacing: Style.spacing.xs

        VoiceButton {
          iconText: root.selfMute ? "\u{f036d}" : "\u{f036c}"
          text: root.selfMute ? "Unmute" : "Mute"
          onClicked: DiscordControl.send("toggleSelfMute")
        }

        VoiceButton {
          iconText: root.selfDeaf ? "\u{f0581}" : "\u{f02cb}"
          text: root.selfDeaf ? "Undeafen" : "Deafen"
          onClicked: DiscordControl.send("toggleSelfDeaf")
        }

        VoiceButton {
          iconText: "\u{f03f5}"   // md-phone_hangup
          text: "Leave"
          danger: true

          onClicked: {
            DiscordControl.send("disconnect")
            root.closePanel()
          }
        }
      }

      PanelSeparator {}

      Repeater {
        model: ScriptModel { values: root.participantIds }
        delegate: Row {
          id: participant
          required property string modelData
          readonly property var person: root.participantById[modelData] || root.withFlags({})
          width: content.width
          spacing: Style.spacing.xs

          Item {
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(26)
            height: width

            Avatar {
              anchors.fill: parent
              anchors.margins: Style.space(2)
              person: participant.person
            }

            Ring {
              anchors.fill: parent
              border.width: root.ringWidth
              border.color: participant.person.speaking
                ? Colors.ok : Util.alpha(Colors.menu.text, 0.18)
            }
          }

          Row {
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width - Style.space(26) - Style.space(74) - parent.spacing * 2
            spacing: Style.spacing.xs
            Label {
              id: nameLabel
              width: Math.min(implicitWidth, parent.width - (youLabel.visible ? youLabel.implicitWidth + parent.spacing : 0))
              text: participant.person.name || ""
              color: participant.person.speaking ? Colors.okText : Colors.menu.text
              elide: Text.ElideRight
              layer.enabled: Style.fx.glow > 0 && participant.person.speaking
              layer.effect: Glow {}
            }
            Label {
              id: youLabel
              visible: !!participant.person.self
              anchors.baseline: nameLabel.baseline
              text: "you"
              dim: true
              caption: true
            }
          }

          Row {
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(74)
            layoutDirection: Qt.RightToLeft
            spacing: Style.spacing.xs

            StatusIcon {
              visible: participant.person.selfDeaf || participant.person.deaf
              text: "\u{f0581}"   // md-volume_off
              color: participant.person.deaf ? Colors.urgentText : Colors.textDim
            }
            StatusIcon {
              visible: participant.person.selfMute || participant.person.mute
              text: "\u{f036d}"   // md-microphone_off
              color: participant.person.mute ? Colors.urgentText : Colors.textDim
            }
            StatusIcon {
              visible: participant.person.video
              text: "\u{f0567}"   // md-video
              dim: true
            }
            StatusIcon {
              visible: participant.person.streaming
              text: "\u{f1483}"   // md-monitor_share
              dim: true
            }
          }
        }
      }
    }
  }
}
