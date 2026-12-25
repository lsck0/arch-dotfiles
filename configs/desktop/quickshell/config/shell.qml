pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import qs.Commons
import qs.Ui
import "plugins/bar"
import "plugins/background"
import "plugins/osd"
import "plugins/clipboard"
import "plugins/appsearch"
import "plugins/power"
import "plugins/overview"
import "plugins/lock"
import "plugins/desktop"
import "plugins/settings"
import "plugins/Plugins.js" as Plugins
import "services"

ShellRoot {
  id: shell

  settings.watchFiles: !lockScreen.locked

  property AppLibrary appLibrary: AppLibrary { }

  readonly property string widgetSettingsPath: Paths.state + "/widget-settings.json"

  property var widgetSettings: ({})

  function settingsForWidget(widgetId) {
    console.assert(!!widgetId, "settingsForWidget: no widget")
    console.assert(Util.isPlainObject(widgetSettings), "settingsForWidget: the settings are no map", widgetSettings)
    var entry = widgetSettings[String(widgetId)]
    return Util.isPlainObject(entry) ? entry : ({})
  }

  function setWidgetSettings(widgetId, settings) {
    console.assert(!!widgetId, "setWidgetSettings: no widget")
    console.assert(Util.isPlainObject(settings), "setWidgetSettings: takes a map of settings, not", widgetId, settings)
    var key = String(widgetId)
    var current = widgetSettings[key]
    if (current && JSON.stringify(current) === JSON.stringify(settings)) return false
    widgetSettings = Util.mapSet(widgetSettings, key, settings)
    widgetSettingsFile.setText(JSON.stringify(widgetSettings, null, 2) + "\n")
    return true
  }

  WatchedFile {
    id: widgetSettingsFile
    path: shell.widgetSettingsPath
    atomicWrites: true
    onLoaded: shell.widgetSettings = Util.parseObject(text())
    onLoadFailed: shell.widgetSettings = ({})
  }

  readonly property string mainScreenName: {
    var one = Hyprland.workspaces.values.find(w => w.id === 1 && w.monitor)
    if (one) return String(one.monitor.name)
    if (workspaceOneRuleMonitor && Util.screenNamed(workspaceOneRuleMonitor)) return workspaceOneRuleMonitor
    var screens = Array.from(Quickshell.screens)
    var origin = screens.find(s => s.x === 0 && s.y === 0) || screens[0]
    return origin ? String(origin.name) : ""
  }

  property string workspaceOneRuleMonitor: ""

  JsonProcess {
    id: workspaceRulesProc
    command: ["hyprctl", "-j", "workspacerules"]
    onParsed: function(rules) {
      var rule = (rules || []).find(r => String(r.workspaceString || "") === "1" && r.monitor)
      shell.workspaceOneRuleMonitor = rule ? String(rule.monitor) : ""
    }
    onFailed: function(error) {
      console.warn("workspacerules parse failed:", error)
      shell.workspaceOneRuleMonitor = ""
    }
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      console.assert(event.name !== undefined, "onRawEvent: no hyprland event", event)
      console.assert(Style.gapsOutProc !== workspaceRulesProc, "onRawEvent: one of the two is not read again")
      if (event.name !== "configreloaded") return
      workspaceRulesProc.running = true
      Style.gapsOutProc.running = true
    }
  }

  Component.onCompleted: workspaceRulesProc.running = true

  Variants {
    id: bars
    model: Quickshell.screens

    Bar {
      shellHost: shell
      mainScreenName: shell.mainScreenName
    }
  }

  // panels with no ipc target or service of their own, built on their first summon; the rest load at start
  readonly property var onDemandPlugins: ["panel.reminders", "panel.speedtest", "panel.wifiqr"]

  Variants {
    id: plugins
    model: Object.keys(Plugins.shell)

    LazyLoader {
      required property string modelData
      active: !shell.onDemandPlugins.includes(modelData)
      source: Qt.resolvedUrl("plugins/" + Plugins.shell[modelData])
      onItemChanged: if (item && "shell" in item) item.shell = shell // qmllint disable missing-property

      // "ok", or why the panel is not open: a panel's open() refuses a payload by returning the reason
      function summon(payload) {
        console.assert(Util.isPlainObject(payload), "summon: takes a payload, not", modelData, payload)
        console.assert(modelData in Plugins.shell, "summon: no such plugin", modelData)
        // activating loads synchronously: no item after it is a failed load
        if (!item) active = true
        if (!item) return "plugin " + modelData + " failed to load"
        if (typeof item.open !== "function") return "plugin " + modelData + " takes no summon" // qmllint disable missing-property
        var refused = item.open(payload) // qmllint disable missing-property
        return typeof refused === "string" && refused !== "" ? refused : "ok"
      }
    }
  }

  function barFor(screen) {
    console.assert(!!screen, "barFor: no screen")
    console.assert(typeof screen !== "string", "barFor: takes a screen, not its name", screen)
    return Array.from(bars.instances).find(b => b.screen === screen) || null
  }

  function plugin(id) {
    console.assert(id in Plugins.shell, "plugin: no such plugin", id)
    console.assert(!onDemandPlugins.includes(id), "plugin: only a summon builds it", id)
    var loader = Array.from(plugins.instances).find(l => l.modelData === id)
    return loader ? loader.item : null
  }

  // "ok", or what was wrong with the summon; wallpaper-picker.nu and alert.nu fall back on anything else
  function summon(id, payloadJson) {
    var loader = Array.from(plugins.instances).find(l => l.modelData === id)
    if (!loader) return "unknown plugin " + id + ", plugins: " + Object.keys(Plugins.shell).join(" ")

    var payload
    try {
      payload = JSON.parse(payloadJson || "{}")
    } catch (e) {
      return "bad payload for " + id + ": " + e.message
    }

    // the panels read fields off the payload: null, numbers and lists would throw there
    if (!Util.isPlainObject(payload)) return "payload for " + id + " is no json object"

    console.assert(id in Plugins.shell, "summon: a loader for no plugin", id)
    console.assert(!Array.isArray(payload), "summon: hands the panel a list", id)
    return loader.summon(payload)
  }

  IpcHandler {
    target: "discord"

    function toggleMute(): string {
      console.assert(DiscordControl.commands.includes("toggleSelfMute"),
        "toggleMute: Discord no longer takes the command", DiscordControl.commands)
      const answer = DiscordControl.send("toggleSelfMute")
      console.assert(answer !== "", "toggleMute: neither done nor refused")
      return answer
    }
  }

  IpcHandler {
    target: "shell"

    function palette(): string {
      var out = {}
      for (const name of ["background", "surface", "foreground", "muted", "accent", "accent2", "urgent", "warn", "ok"])
        out[name] = [Colors[name].r, Colors[name].g, Colors[name].b]
      console.assert(Object.keys(out).length === 9, "palette: a color is left out", Object.keys(out))
      console.assert(Object.keys(out).every(name => out[name].every(part => part <= 1)),
        "palette: parts go from 0 to 1")
      return JSON.stringify(out)
    }

    function reloadPowerMode(): string {
      console.assert(Power !== null, "reloadPowerMode: no power state to read")
      console.assert(typeof Power.saver === "boolean", "reloadPowerMode: the mode is unread", Power.saver)
      Power.reload()
      return "ok"
    }

    function reloadTimezone(): string {
      console.assert(CalendarState.nowMs > 0, "reloadTimezone: the calendar has no day yet", CalendarState.nowMs)
      CalendarState.timezoneReload()
      console.assert(Math.abs(Date.now() - CalendarState.nowMs) < 60 * 1000,
        "reloadTimezone: the calendar keeps the old day", CalendarState.nowMs)
      return "ok"
    }

    function summon(id: string, payloadJson: string): string {
      var answer = shell.summon(id, payloadJson)
      console.assert(answer !== "", "summon: neither summoned nor refused", id)
      console.assert(typeof answer === "string", "summon: qs prints a text, not", id, answer)
      if (answer !== "ok") console.warn("summon:", answer)
      return answer
    }
  }

  Background { id: background }
  DesktopWidgets {
    mainScreenName: shell.mainScreenName
    shellHost: shell
    wallpaper: background.displayedBackground
    wallpaperChanging: background.incomingBackground !== ""
  }
  Osd {}
  ScrimLayer {}
  Clipboard { id: clipboard }
  AppSearch { appLibrary: shell.appLibrary; onClipboardRequested: clipboard.open() }
  PowerMenu {}
  Overview {}
  Settings {}
  Lock { id: lockScreen; mainScreenName: shell.mainScreenName }
}
