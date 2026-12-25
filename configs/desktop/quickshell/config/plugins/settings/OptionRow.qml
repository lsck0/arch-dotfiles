pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Ui
import "Schema.js" as Schema

Item {
  id: row

  property var option: ({})
  // shown instead of the option's label: a search's "proxychains Enabled"
  property string title: ""
  property var value
  property bool pending: false
  property string error: ""
  property bool hasCursor: false
  property bool expanded: false
  property int choiceCursor: -1
  property var listed: []
  property string choiceFilter: ""
  property bool editing: false
  property string draft: ""
  // the caption's doc instead of the option's: a folded module's enable names its module
  property string doc: ""
  // the layer a change goes to (platform, profile), "" for one with no choice; targetable: a click flips it
  property string target: ""
  property bool targetable: false

  signal selectRequested()
  signal changeRequested(var value)
  signal resetRequested()
  signal editRequested()
  signal draftEdited(string text)
  signal submitted()
  // the field lost focus while editing: a click outside the window's rows, or into another app
  signal fieldLeft()
  signal expandRequested()
  signal browseRequested()
  signal targetRequested()

  readonly property string type: String(option.type || "")
  readonly property bool numeric: type === "int" || type === "float"
  // a read-only bool (a module's enable bound to the platform file) still reads as [on]/[off], only without the click
  readonly property bool fixedBool: type === "fixed" && /^bool\??$/.test(String(option.nuType || ""))
  readonly property bool segmented: Schema.segmented(option)
  readonly property bool multi: type === "multi"
  readonly property bool sequence: type === "sequence"
  readonly property bool picking: multi || sequence || (type === "enum" && !segmented)
  readonly property bool typed: numeric || ["string", "path", "list", "json", "filesize"].indexOf(type) >= 0
  readonly property var choices: segmented ? option.choices.map(function (c) { return { value: c, label: Schema.choiceLabel(row.option, c) } }) : []
  readonly property int pageStart: Schema.choicePageStart(choiceCursor)
  readonly property var page: listed.slice(pageStart, pageStart + Schema.choicePageSize)
    .map(function (c) { return { value: c, label: Schema.choiceLabel(row.option, c) } })

  // the glass setting lifts a floor that follows the theme, Blur and the power saver: its tag shows what the shell runs with
  readonly property string glassKey: "glass_opacity"

  readonly property var tags: {
    // pending in a word: accent2Text is near warnText in half the palettes, colour alone reads as the [relogin] warning
    // a tag says only what is not the default: a pending value, a layer holding it, a cost beyond the next apply
    var source = String(option.source || "")
    var out = pending ? [{ text: "pending", color: Colors.accent2Text }] : []
    // the layer: where the value sits, or where a change goes while the row is lit or pending
    var layer = row.target && (lit || pending || source in Schema.layerLabels) ? row.target : ""
    if (layer) out.push({ text: Schema.layerLabels[layer], color: Colors.menu.text, faint: true, target: row.targetable })
    else if (source === "detected") out.push({ text: source, color: Colors.menu.text, faint: true })
    if (Schema.applyCosts.indexOf(option.apply) >= 0)
      out.push(option.apply === "relogin" || option.apply === "reboot"
        ? { text: option.apply, color: option.apply === "relogin" ? Colors.warnText : Colors.urgentText }
        : { text: option.apply, color: Colors.menu.text, faint: true })
    if (option.key === glassKey) out.push({ text: "applied " + Style.translucency.shell.toFixed(2) + (Style.translucency.solid ? " :: solid" : ""),
      color: Colors.menu.text, faint: true })
    if (Schema.resettable(option) && (lit || pending))
      out.push({ text: "reset", color: Colors.accentText, reset: true })

    return out
  }

  readonly property bool lit: hasCursor || rowMouse.containsMouse

  implicitHeight: body.implicitHeight + Style.spacing.md * 2

  readonly property TextField field: fieldLoader.item as TextField

  function syncField() {
    if (!row.field) return
    var text = row.editing ? row.draft : Schema.toText(row.option, row.value)
    console.assert(typeof text === "string", "syncField: the field would show no text", typeof text)
    console.assert(!row.editing || row.option.type !== "fixed", "syncField: a read-only option is edited", row.option.key)
    if (row.field.text !== text) row.field.text = text
  }

  onValueChanged: syncField()
  onDraftChanged: syncField()

  onEditingChanged: {
    syncField()
    if (row.editing && row.field) {
      row.field.forceActiveFocus()
      row.field.selectAll()
    }
  }

  CursorFill {
    anchors.fill: parent
    hasCursor: row.hasCursor
    hovered: rowMouse.containsMouse
  }

  MouseArea {
    id: rowMouse
    anchors.fill: parent
    hoverEnabled: true
    onClicked: row.selectRequested()
  }

  HudFrame { shown: row.hasCursor }

  Column {
    id: body
    x: Style.spacing.md
    y: Style.spacing.md
    width: row.width - Style.spacing.md * 2
    spacing: Style.spacing.xs

    Item {
      width: parent.width
      height: Math.max(head.implicitHeight, Style.row.control)

      Row {
        id: head
        anchors.left: parent.left
        anchors.right: control.left
        anchors.rightMargin: Style.spacing.md
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.spacing.xs

        Label {
          id: title
          anchors.verticalCenter: parent.verticalCenter
          width: Math.max(0, Math.min(implicitWidth, head.width - tagRow.implicitWidth - head.spacing))
          // the cursor's "> " as an indent, so a second line lines up under the first
          leftPadding: indent.advanceWidth
          text: (row.title || row.option.label || row.option.key) + (row.pending ? " *" : "")
          color: row.pending ? Colors.textOnRow(Colors.accent2Text, row.lit) : row.hasCursor ? Colors.menu.selectedText : Colors.menu.text
          font.bold: row.pending
          font.capitalization: Font.AllUppercase
          font.letterSpacing: Style.labelTracking
          // a label past its room takes a second line before it loses words
          wrapMode: Text.Wrap
          maximumLineCount: 2
          elide: Text.ElideRight

          TextMetrics { id: indent; font: title.font; text: "> " }

          Label {
            visible: row.hasCursor
            y: title.topPadding
            text: ">"
            color: title.color
            font: title.font
          }
        }

        Row {
          id: tagRow
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.spacing.xs

          Repeater {
            model: row.tags

            Label {
              required property var modelData
              text: "[" + modelData.text + "]"
              color: modelData.faint ? (row.lit ? modelData.color : Colors.textDim) : Colors.textOnRow(modelData.color, row.lit)
              caption: true

              MouseArea {
                anchors.fill: parent
                enabled: parent.modelData.reset === true || parent.modelData.target === true
                cursorShape: Qt.PointingHandCursor
                onClicked: parent.modelData.reset ? row.resetRequested() : row.targetRequested()
              }
            }
          }
        }
      }

      Item {
        id: control
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        // a toggle or a [choice v] needs a sliver: the label keeps the rest of the row
        width: row.type === "bool" || row.fixedBool || row.picking ? Math.max(Style.space(120), choice.implicitWidth) : Style.space(280)
        height: parent.height

        Loader {
          active: row.type === "bool" || row.fixedBool
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter

          sourceComponent: Toggle {
            checked: row.value === true
            interactive: false
            hasCursor: row.hasCursor

            MouseArea {
              anchors.fill: parent
              enabled: !row.fixedBool
              cursorShape: Qt.PointingHandCursor
              onClicked: row.changeRequested(!row.value)
            }
          }
        }

        Loader {
          active: row.type === "enum" && row.segmented
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter

          sourceComponent: ButtonGroup {
            options: row.choices
            value: String(row.value)
            upper: false
            focusable: false
            onChanged: function (picked) { row.changeRequested(row.option.choices.find(function (c) { return String(c) === picked })) }
          }
        }

        Label {
          id: choice
          visible: row.picking
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          text: "[" + (row.multi ? (row.value || []).length + "/" + (row.option.choices || []).length
            : row.sequence ? "add" : Schema.choiceLabel(row.option, row.value))
            + (row.expanded ? " ^]" : " v]")
          color: row.expanded ? Colors.textOnRow(Colors.accentText, row.lit) : Colors.menu.text

          MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: row.expandRequested()
          }
        }

        Loader {
          active: Schema.sliderable(row.option)
          anchors.left: parent.left
          anchors.right: fieldLoader.left
          anchors.rightMargin: Style.spacing.md
          anchors.verticalCenter: parent.verticalCenter

          sourceComponent: Slider {
            activeFocusOnTab: false
            value: Number(row.value) || 0
            minimum: Number(row.option.min)
            maximum: Number(row.option.max)
            step: Schema.step(row.option)
            integer: row.type === "int"
            onReleased: function (picked) { row.changeRequested(Schema.snap(row.option, picked)) }
          }
        }

        Loader {
          id: fieldLoader
          active: row.typed
          anchors.right: browse.visible ? browse.left : parent.right
          anchors.rightMargin: browse.visible ? Style.spacing.sm : 0
          anchors.verticalCenter: parent.verticalCenter
          width: row.numeric || row.type === "filesize" ? Style.space(96) : parent.width - (browse.visible ? browse.width + Style.spacing.sm : 0)
          onLoaded: row.syncField()

          sourceComponent: TextField {
            verticalPadding: Style.spacing.xs
            activeFocusOnTab: false
            hasCursor: row.hasCursor && !row.editing
            horizontalAlignment: row.numeric || row.type === "filesize" ? TextInput.AlignRight : TextInput.AlignLeft
            placeholderText: row.type === "list" ? "add an entry" : ""

            onTextEdited: row.draftEdited(text)
            onActiveFocusChanged: {
              if (activeFocus && !row.editing) row.editRequested()
              else if (!activeFocus && row.editing) row.fieldLeft()
            }

            Keys.onPressed: function (event) {
              if (event.accepted) return
              if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                row.submitted()
                event.accepted = true
              } else if (event.key === Qt.Key_Backspace && row.type === "list" && text === "") {
                const list = row.value || []
                if (list.length > 0) row.changeRequested(list.slice(0, -1))
                event.accepted = true
              }
            }
          }
        }

        // a read-only value, or the monitors editor's saved outputs, its fields in the rows below
        Label {
          visible: (row.type === "fixed" && !row.fixedBool) || row.type === "display"
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          width: parent.width
          horizontalAlignment: Text.AlignRight
          text: Schema.toText(row.option, row.value)
          dim: true
          highlighted: row.lit
          elide: Text.ElideMiddle
        }

        Label {
          id: browse
          visible: row.type === "path"
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          text: "[browse]"
          color: Colors.textOnRow(Colors.accentText, row.lit)
          caption: true
          font.bold: true

          MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: row.browseRequested()
          }
        }
      }
    }

    // the cursor row's doc and default, lined up under its label
    Label {
      width: parent.width
      visible: row.hasCursor && text !== ""
      leftPadding: indent.advanceWidth
      text: Schema.caption(row.option, row.doc)
      dim: true
      highlighted: row.lit
      caption: true
      // wrapped whole: an elided doc would cut the default at its end
      wrapMode: Text.Wrap
    }

    Column {
      x: Style.spacing.lg
      width: parent.width - x
      spacing: Style.spacing.xs

      Label {
        width: parent.width
        visible: row.expanded && (row.choiceFilter !== "" || row.listed.length > Schema.choicePageSize)
        text: (row.listed.length === 0 ? "> NO MATCH"
          : (row.pageStart + 1) + "-" + (row.pageStart + row.page.length) + " OF " + row.listed.length)
          + (row.choiceFilter ? " :: " + row.choiceFilter : "")
        color: Colors.accentText
        caption: true
      }

      // the value: a list's and a sequence's entries, each removed by its x; a multi's picks open its choices
      Flow {
        width: parent.width
        visible: row.type === "list" || row.sequence || (row.multi && !row.expanded)
        spacing: Style.spacing.xs

        Repeater {
          model: parent.visible ? (row.value || []) : []

          Button {
            variant: "chip"
            required property var modelData
            required property int index
            text: Schema.choiceLabel(row.option, modelData) + (row.multi ? "" : "  x")
            upper: false
            selected: row.multi

            onClicked: {
              if (row.multi) {
                row.expandRequested()
                return
              }

              const list = (row.value || []).slice()
              list.splice(index, 1)
              row.changeRequested(list)
            }
          }
        }
      }

      Flow {
        width: parent.width
        visible: row.expanded
        spacing: Style.spacing.xs

        Repeater {
          model: row.expanded ? row.page : []

          Button {
            variant: "chip"
            required property var modelData
            required property int index
            readonly property bool cursor: row.pageStart + index === row.choiceCursor
            text: (row.sequence ? "+ " : "") + modelData.label
            upper: false
            selected: row.multi ? (row.value || []).indexOf(modelData.value) >= 0 : cursor
            hasCursor: (row.multi || row.sequence) && cursor
            onClicked: row.changeRequested(Schema.choicePicked(row.option, row.value, modelData.value))
          }
        }
      }

      Label {
        width: parent.width
        visible: row.error !== ""
        text: "x " + row.error
        color: Colors.textOnRow(Colors.urgentText, row.lit)
        caption: true
        wrapMode: Text.Wrap
      }
    }
  }
}
