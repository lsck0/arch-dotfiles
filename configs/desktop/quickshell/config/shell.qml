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
    var entry = widgetSettings[String(widgetId)]
    return Util.isPlainObject(entry) ? entry : ({})
  }

  function setWidgetSettings(widgetId, settings) {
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
        // activating loads synchronously: no item after it is a failed load
        if (!item) active = true
        if (!item) return "plugin " + modelData + " failed to load"
        if (typeof item.open !== "function") return "plugin " + modelData + " takes no summon" // qmllint disable missing-property
        var refused = item.open(payload) // qmllint disable missing-property
        return typeof refused === "string" && refused !== "" ? refused : "ok"
      }
    }
  }

  function barFor(screen) { return Array.from(bars.instances).find(b => b.screen === screen) || null }

  function plugin(id) {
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

    return loader.summon(payload)
  }

  IpcHandler {
    target: "discord"

    function toggleMute(): string { return DiscordControl.send("toggleSelfMute") }
  }

  IpcHandler {
    target: "shell"

    function palette(): string {
      var out = {}
      for (const name of ["background", "surface", "foreground", "muted", "accent", "accent2", "urgent", "warn", "ok"])
        out[name] = [Colors[name].r, Colors[name].g, Colors[name].b]
      return JSON.stringify(out)
    }

    function reloadPowerMode(): string {
      Power.reload()
      return "ok"
    }

    function reloadTimezone(): string {
      CalendarState.timezoneReload()
      return "ok"
    }

    function summon(id: string, payloadJson: string): string {
      var answer = shell.summon(id, payloadJson)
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
