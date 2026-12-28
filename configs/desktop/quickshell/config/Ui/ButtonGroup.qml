pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons

// one focus stop, h and l move inside; with a width set the chips wrap onto further lines when they do not fit
Flow {
  id: root

  property var options: []
  property string value: ""
  property bool focusable: true
  property bool fill: false
  // choices render uppercase; a group of names (devices) opts out
  property bool upper: true

  property int focusedIndex: -1

  signal changed(string value)

  spacing: Style.spacing.sm

  readonly property int slack: {
    if (!fill || chips.count === 0) return 0
    var natural = spacing * (chips.count - 1)

    for (let i = 0; i < chips.count; i++) {
      let item = chips.itemAt(i)
      if (!item) return 0
      natural += item.implicitWidth
    }

    return Math.max(0, Math.floor(width - natural))
  }

  activeFocusOnTab: focusable

  function optionValue(o) {
    console.assert(!o || typeof o !== "object" || o.value !== undefined, "optionValue: an option without a value", o)
    const chosen = (o && typeof o === "object") ? String(o.value) : String(o)
    console.assert(chosen !== "undefined", "optionValue: no option")
    return chosen
  }
  // a mixed-case tail after the label: a name (a monitor) the uppercasing would garble
  function optionSuffix(o) {
    console.assert(!o || o.suffix === undefined || typeof o.suffix === "string",
      "optionSuffix: a suffix that is no text", o)
    console.assert(!o || o.suffix === undefined || o.label !== undefined, "optionSuffix: a suffix after no label", o)
    return (o && typeof o === "object" && o.suffix !== undefined) ? String(o.suffix) : ""
  }
  function optionLabel(o) {
    const label = (o && typeof o === "object" && o.label !== undefined) ? String(o.label) : String(o)
    console.assert(label !== "[object Object]", "optionLabel: an option without a label", JSON.stringify(o))
    console.assert(label !== "undefined", "optionLabel: no option")
    return label
  }

  function selectedOptionIndex() {
    console.assert(Util.isList(options), "selectedOptionIndex: the options are no list", options)
    const index = options.findIndex(function (option) { return optionValue(option) === value })
    console.assert(options.filter(option => optionValue(option) === value).length <= 1,
      "selectedOptionIndex: two options share a value", value)
    return index
  }

  onActiveFocusChanged: focusedIndex = activeFocus ? Math.max(0, selectedOptionIndex()) : -1
  onValueChanged: if (activeFocus) focusedIndex = Math.max(0, selectedOptionIndex())

  Keys.priority: Keys.BeforeItem
  Keys.onPressed: function(event) {
    var from = Math.max(0, focusedIndex)

    if (event.key === Qt.Key_Left || event.text === "h") focusedIndex = Math.max(0, from - 1)
    else if (event.key === Qt.Key_Right || event.text === "l") focusedIndex = Math.min(options.length - 1, from + 1)
    else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
      if (focusedIndex >= 0 && focusedIndex < options.length) root.changed(optionValue(options[focusedIndex]))
    } else return

    event.accepted = true
  }

  Repeater {
    id: chips
    model: root.options

    delegate: Button {
      variant: "chip"
      required property var modelData
      required property int index
      readonly property int share: Math.floor(root.slack / Math.max(1, chips.count))
      width: implicitWidth + (index === chips.count - 1 ? root.slack - share * (chips.count - 1) : share)
      text: root.optionLabel(modelData)
      suffix: root.optionSuffix(modelData)
      upper: root.upper
      tooltipText: modelData && typeof modelData === "object" && modelData.tooltip ? String(modelData.tooltip) : ""
      selected: root.optionValue(modelData) === root.value
      busy: !!modelData && typeof modelData === "object" && modelData.busy === true
      hasCursor: focused
      focused: root.activeFocus && root.focusedIndex === index
      onClicked: {
        root.focusedIndex = index
        root.changed(root.optionValue(modelData))
      }
    }
  }
}
