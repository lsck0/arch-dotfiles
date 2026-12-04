pragma Singleton
import QtQuick
import Quickshell

// prefs.json from prefs-config in mod.nu; a missing file or key keeps the default
QtObject {
  id: root

  property bool motion: true
  property bool glitch: true
  property bool desktopQuote: true
  property string desktopQuotesFile: ""
  property bool desktopAgenda: true
  property bool desktopBlur: false
  property bool lockMedia: true
  property bool lockNotifications: true
  property string notificationPosition: "right"
  property bool barSpectrum: true
  property string trayDefault: "drawer"
  // electricity_price_per_kwh's default in mod.nu, in euro
  readonly property real electricityPriceDefault: 0.35
  property real electricityPricePerKwh: electricityPriceDefault

  property WatchedFile file: WatchedFile {
    path: Quickshell.shellDir + "/prefs.json"
    blockLoading: true
    onLoaded: root.apply(Util.parseObject(text()))
  }

  function apply(prefs) {
    const flag = (key, fallback) => typeof prefs[key] === "boolean" ? prefs[key] : fallback
    root.motion = flag("motion", true)
    root.glitch = flag("glitch", true)
    root.desktopQuote = flag("desktopQuote", true)
    root.desktopQuotesFile = typeof prefs.desktopQuotesFile === "string" ? prefs.desktopQuotesFile : ""
    root.desktopAgenda = flag("desktopAgenda", true)
    root.desktopBlur = flag("desktopBlur", false)
    root.lockMedia = flag("lockMedia", true)
    root.lockNotifications = flag("lockNotifications", true)
    root.notificationPosition = prefs.notificationPosition === "left" ? "left" : "right"
    root.barSpectrum = flag("barSpectrum", true)
    root.trayDefault = ["pinned", "hidden"].indexOf(prefs.trayDefault) >= 0 ? prefs.trayDefault : "drawer"
    const price = prefs.electricityPricePerKwh
    root.electricityPricePerKwh = typeof price === "number" && price >= 0 ? price : root.electricityPriceDefault
  }
}
