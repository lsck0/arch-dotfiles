pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Services.UPower

// The laptop battery as the bar, its System panel and the lock screen read it, and its one low and one critical toast
// per discharge. The levels are Util's, which base/tlp also hands UPower (UPOWER_LEVELS) for its critical action.
Singleton {
  id: root

  readonly property var device: UPower.displayDevice
  // the display device exists before UPower answered, its properties then arrive one by one: 0% until ready
  readonly property bool present: !!device && device.ready && device.isPresent === true
  readonly property bool onBattery: UPower.onBattery === true
  readonly property real fraction: present ? Math.max(0, Math.min(1, device.percentage)) : 0
  readonly property int percent: Math.round(fraction * 100)
  readonly property bool charging: present && device.state === UPowerDeviceState.Charging
  // the display device is a composite without a health reading: the cell itself has one
  readonly property var cell: (UPower.devices.values || []).find(d => d.isLaptopBattery && d.isPresent) ?? null // qmllint disable missing-property
  readonly property int healthPercent: cell && cell.healthSupported ? Math.round(cell.healthPercentage) : -1
  readonly property real rateW: present ? Math.abs(Number(device.changeRate) || 0) : 0

  // plugged in and not charging below full: a charge threshold holds it (tlp's charge_stop), or the firmware waits
  readonly property bool held: {
    if (!present || onBattery || device.state === UPowerDeviceState.Discharging) return false
    if (device.state === UPowerDeviceState.PendingCharge) return true
    if (device.state === UPowerDeviceState.FullyCharged) return fraction < 0.99
    if (device.state !== UPowerDeviceState.Charging || fraction >= 0.99) return false
    return Number(device.changeRate || 0) <= 0.2 || Number(device.timeToFull || 0) >= 8 * 60 * 60
  }

  readonly property string level: !present || !onBattery ? ""
    : percent <= Util.batteryCriticalPercent ? "critical"
    : percent <= Util.batteryLowPercent ? "low" : ""
  readonly property var levelRank: ({ "": 0, "low": 1, "critical": 2 })

  // what the battery is doing, not which way the cable points: full or held at a charge threshold is "on AC"
  readonly property string note: !present ? "" : onBattery ? "discharging" : held ? "on AC"
    : device.state === UPowerDeviceState.FullyCharged ? "full" : charging ? "charging" : "on AC"

  // until empty on battery, until full while charging: 3h 20m
  readonly property string timeText: {
    if (!present || (!onBattery && !charging)) return ""
    var total = Math.max(0, Math.round(Number(onBattery ? device.timeToEmpty : device.timeToFull) || 0))
    var hours = Math.floor(total / 3600)
    var minutes = Math.floor(total % 3600 / 60)
    if (hours <= 0 && minutes <= 0) return ""
    return hours <= 0 ? minutes + "m" : hours + "h " + minutes + "m"
  }

  readonly property string icon: {
    if (!present) return ""
    var charge = ["\u{f089c}", "\u{f0086}", "\u{f0087}", "\u{f0088}", "\u{f089d}", "\u{f0089}", "\u{f089e}", "\u{f008a}", "\u{f008b}", "\u{f0085}"]
    var plain = ["\u{f007a}", "\u{f007b}", "\u{f007c}", "\u{f007d}", "\u{f007e}", "\u{f007f}", "\u{f0080}", "\u{f0081}", "\u{f0082}", "\u{f0079}"]
    var index = Math.max(0, Math.min(9, Math.floor(fraction * 10)))
    if (held) return plain[index]
    if (device.state === UPowerDeviceState.FullyCharged) return "\u{f0085}"
    return onBattery ? plain[index] : charge[index]
  }

  // NotificationLogic.js lets this app's critical toast through do not disturb
  readonly property string toastApp: "Battery"
  readonly property string alertGlyph: "\u{f0083}"

  // a level once per discharge: a reload keeps what was said, the cable going in clears it
  PersistentProperties {
    id: told
    reloadableId: "battery-toasts"
    property string level: ""
  }

  function warn() {
    console.assert(levelRank[level] !== undefined, "warn: no such level", level)
    if (!onBattery) told.level = ""
    if (levelRank[level] <= levelRank[told.level]) return
    console.assert(onBattery, "warn: warns while plugged in", level)
    told.level = level
    var critical = level === "critical"
    Quickshell.execDetached(["notify-send", "-a", toastApp, "-u", critical ? "critical" : "normal",
      "-h", "string:lsck0-glyph:" + alertGlyph, "--", critical ? "Battery critical" : "Battery low",
      percent + "%" + (timeText ? " :: " + timeText + " left" : "")])
  }

  onLevelChanged: warn()
  onOnBatteryChanged: warn()
  Component.onCompleted: warn()
}
