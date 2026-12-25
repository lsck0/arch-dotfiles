pragma Singleton
import QtQuick
import Quickshell

// prefs.json from prefs-config in mod.nu; a missing file or key keeps the default
QtObject {
  id: root

  // the options' defaults in mod.nu, held to them by desktop.test.nu
  readonly property var defaults: ({
    motion: true,
    glitch: true,
    desktopQuote: true,
    desktopQuotesFile: "",
    desktopAgenda: true,
    desktopBlur: false,
    lockMedia: true,
    lockNotifications: true,
    notificationPosition: "right",
    notificationLowSeconds: 5,
    notificationNormalSeconds: 8,
    notificationMaxSeconds: 30,
    notificationHistoryMax: 30,
    clipboardMaxAgeHours: 12,
    barSpectrum: true,
    trayDefault: "drawer",
    // in euro
    electricityPricePerKwh: 0.35
  })

  property bool motion: defaults.motion
  property bool glitch: defaults.glitch
  property bool desktopQuote: defaults.desktopQuote
  property string desktopQuotesFile: defaults.desktopQuotesFile
  property bool desktopAgenda: defaults.desktopAgenda
  property bool desktopBlur: defaults.desktopBlur
  property bool lockMedia: defaults.lockMedia
  property bool lockNotifications: defaults.lockNotifications
  property string notificationPosition: defaults.notificationPosition
  property int notificationLowSeconds: defaults.notificationLowSeconds
  property int notificationNormalSeconds: defaults.notificationNormalSeconds
  property int notificationMaxSeconds: defaults.notificationMaxSeconds
  property int notificationHistoryMax: defaults.notificationHistoryMax
  property int clipboardMaxAgeHours: defaults.clipboardMaxAgeHours
  property bool barSpectrum: defaults.barSpectrum
  property string trayDefault: defaults.trayDefault
  property real electricityPricePerKwh: defaults.electricityPricePerKwh

  property WatchedFile file: WatchedFile {
    path: Quickshell.shellDir + "/prefs.json"
    blockLoading: true
    onLoaded: root.apply(Util.parseObject(text()))
  }

  // booleans and counts by their default's type; strings, enums and the price by their own guard
  function apply(prefs) {
    console.assert(Util.isPlainObject(prefs), "apply: takes the parsed file, not", prefs)
    const defaults = root.defaults
    for (const key in defaults) {
      const fallback = defaults[key]
      const value = prefs[key]
      if (typeof fallback === "boolean") root[key] = typeof value === "boolean" ? value : fallback
      else if (Number.isInteger(fallback)) root[key] = Number(value) > 0 ? Math.round(Number(value)) : fallback
    }
    root.desktopQuotesFile = typeof prefs.desktopQuotesFile === "string" ? prefs.desktopQuotesFile : defaults.desktopQuotesFile
    root.notificationPosition = prefs.notificationPosition === "left" ? "left" : defaults.notificationPosition
    root.trayDefault = ["pinned", "hidden"].indexOf(prefs.trayDefault) >= 0 ? prefs.trayDefault : defaults.trayDefault
    const price = prefs.electricityPricePerKwh
    root.electricityPricePerKwh = typeof price === "number" && price >= 0 ? price : defaults.electricityPricePerKwh
    console.assert(Object.keys(defaults).every(key => typeof root[key] === typeof defaults[key]),
      "apply: an option changed its type", Object.keys(defaults))
  }
}
