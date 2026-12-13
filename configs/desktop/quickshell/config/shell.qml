pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import qs.Commons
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
      // the summon that built the panel, opened once it is there
      property var pendingPayload: null
      active: !shell.onDemandPlugins.includes(modelData)
      source: Qt.resolvedUrl("plugins/" + Plugins.shell[modelData])
      onItemChanged: {
        if (!item) return
        if ("shell" in item) item.shell = shell // qmllint disable missing-property
        if (pendingPayload === null) return
        var payload = pendingPayload
        pendingPayload = null
        open(item, payload)
      }

      function open(panel, payload) {
        if (typeof panel.open !== "function") {
          console.warn("summon: no plugin", modelData)
          return false
        }
        panel.open(payload)
        return true
      }

      function summon(payload) {
        if (item) return open(item, payload)
        pendingPayload = payload
        active = true
        return true
      }
    }
  }

  function barFor(screen) { return Array.from(bars.instances).find(b => b.screen === screen) || null }

  function plugin(id) {
    var loader = Array.from(plugins.instances).find(l => l.modelData === id)
    return loader ? loader.item : null
  }

  function summon(id, payloadJson) {
    var loader = Array.from(plugins.instances).find(l => l.modelData === id)

    if (!loader) {
      console.warn("summon: no plugin", id)
      return false
    }

    var payload
    try {
      payload = JSON.parse(payloadJson || "{}")
    } catch (e) {
      console.warn("summon: bad payload for", id, e)
      return false
    }

    // the panels read fields off the payload: null, numbers and lists would throw there
    if (!Util.isPlainObject(payload)) {
      console.warn("summon: payload for", id, "is no object")
      return false
    }

    return loader.summon(payload)
  }

  IpcHandler {
    target: "discord"

    function toggleMute(): bool { return DiscordControl.send("toggleSelfMute") }
  }

  IpcHandler {
    target: "shell"

    function palette(): string {
      var out = {}
      for (const name of ["background", "surface", "foreground", "muted", "accent", "accent2", "urgent", "warn", "ok"])
        out[name] = [Colors[name].r, Colors[name].g, Colors[name].b]
      return JSON.stringify(Object.assign(out, {
        glowStrength: Style.fx.glow, scanlineOpacity: Style.fx.scanlineOpacity, scanlineSpacing: Style.fx.scanlineSpacing
      }))
    }

    function reloadPowerMode(): void {
      Power.reload()
    }

    function reloadTimezone(): void {
      CalendarState.timezoneReload()
    }

    function summon(id: string, payloadJson: string): string {
      return shell.summon(id, payloadJson) ? "ok" : "unknown"
    }
  }

  Background { id: background }
  DesktopWidgets { mainScreenName: shell.mainScreenName; shellHost: shell; wallpaper: background.displayedBackground; wallpaperChanging: background.incomingBackground !== "" }
  Osd {}
  Clipboard {}
  AppSearch { appLibrary: shell.appLibrary }
  PowerMenu {}
  Overview {}
  Settings {}
  Lock { id: lockScreen; mainScreenName: shell.mainScreenName }
}
