#!/usr/bin/env -S nu --no-config-file
# Fluxer's voice call for the quickshell widget, pushed by a page script over CDP, in the Discord plugin's shape.

use std/assert

const REPO = path self | path expand | path dirname --num-levels 5
use ($REPO | path join scripts lib state.nu) [save-atomic]

export const DEVTOOLS_PORT = 9234
const BINDING = "qsFluxerVoice"
const STATE_FILE = "quickshell-fluxer-voice.json"
# a websocket frame holds a whole snapshot, avatars urls and all
const FRAME_BYTES = 4194304
# a port that is not Fluxer's is no fault of the helper's: a clean exit keeps failure-notify quiet
const EXIT_REFUSED = 0
# Fluxer's scope starts the helper before Fluxer opens the port and loads its page
const START_WAIT = 1min
const PROBE_INTERVAL = 1sec
# any uid may bind the port while Fluxer is down: only this uid's listener and a debugger url on it are followed
const DEBUGGER_PREFIX = $"ws://127.0.0.1:($DEVTOOLS_PORT)/"
# a foreign listener is logged once while it holds the port, not on every Fluxer start
const FOREIGN_MARK = "fluxer-voice-foreign"

# Stores by this release's module ids, then by shape after an update; HEARTBEAT beats the widget's 50 s stale check.
const PAGE_SCRIPT = '
(() => {
  if (window.__qsFluxerVoice) { window.__qsFluxerVoice.publish(true); return; }
  const HEARTBEAT = 20000, COALESCE = 150, IDS = { channels: "97441", guilds: "16321", avatars: "438931" };
  let req = null, stores = null, last = "", pending = false;
  const send = (text) => { try { window.qsFluxerVoice(text); } catch (e) {} };
  const findStores = () => {
    if (stores) return stores;
    if (!req) { try { window.rspackChunkfluxer_app.push([[Symbol("qs-voice")], {}, (r) => { req = r; }]); } catch (e) {} }
    if (!req) return {};
    const pick = (ids, test) => {
      for (const id of ids) {
        let e; try { e = req(id); } catch (x) { continue; }
        for (const k of Object.keys(e || {})) { try { if (test(e[k])) return e[k]; } catch (x) {} }
      }
      return null;
    };
    const store = (fn) => (v) => v && typeof v === "object" && typeof v[fn] === "function";
    const avatar = (v) => typeof v === "function" && Function.prototype.toString.call(v).includes("\"avatars\"")
      && /\/avatars\/1\/abc\.png/.test(String(v({ id: "1", avatar: "abc" })));
    const find = (id, test) => pick([id], test) || pick(Object.keys(req.m), test);
    stores = { channels: find(IDS.channels, store("getChannel")), guilds: find(IDS.guilds, store("getGuild")),
      avatar: find(IDS.avatars, avatar) };
    return stores;
  };
  const snapshot = () => {
    const f = window._mediaEngineFacade;
    if (!f || !f.connected || !f.channelId) return { inVoice: false };
    const s = findStores();
    const me = (f.getCurrentUserVoiceState && f.getCurrentUserVoiceState()) || {};
    const speaking = new Set(Object.values(f.participants || {}).filter((p) => p.isSpeaking).map((p) => String(p.userId)));
    const seen = new Set();
    const participants = [];
    for (const st of Object.values(f.getAllVoiceStatesInChannel(f.guildId, f.channelId) || {})) {
      const id = String(st.user_id);
      if (seen.has(id)) continue;
      seen.add(id);
      const u = (st.member && st.member.user) || {};
      participants.push({
        id, name: String((st.member && st.member.nick) || u.global_name || u.username || id),
        avatar: u.avatar && s.avatar ? String(s.avatar({ id, avatar: u.avatar })).replace(/size=\d+/, "size=64") : "",
        self: id === String(me.user_id), mute: !!st.mute, selfMute: !!st.self_mute, deaf: !!st.deaf,
        selfDeaf: !!st.self_deaf, video: !!st.self_video, streaming: !!st.self_stream, speaking: speaking.has(id),
      });
    }
    participants.sort((a, b) => (a.self !== b.self ? (a.self ? -1 : 1) : a.name.localeCompare(b.name)));
    const channel = s.channels && s.channels.getChannel(f.channelId);
    const guild = f.guildId && s.guilds ? s.guilds.getGuild(f.guildId) : null;
    return { inVoice: true, channel: String((channel && channel.name) || ""), guild: String((guild && guild.name) || ""),
      selfMute: !!me.self_mute, selfDeaf: !!me.self_deaf, participants };
  };
  const publish = (force) => {
    let snap;
    try { snap = snapshot(); } catch (e) { snap = { inVoice: false }; }
    const key = JSON.stringify(snap);
    if (!force && key === last) return;
    last = key;
    send(JSON.stringify(snap.inVoice ? Object.assign({ updatedAt: Date.now() }, snap) : snap));
  };
  const changed = () => {
    if (pending) return;
    pending = true;
    setTimeout(() => { pending = false; publish(false); }, COALESCE);
  };
  window.__qsFluxerVoice = { publish };
  const start = () => {
    const f = window._mediaEngineFacade;
    if (!f || typeof f.subscribe !== "function") { setTimeout(start, 2000); return; }
    f.subscribe(changed);
    setInterval(() => { if (last.startsWith("{\"inVoice\":true")) publish(true); }, HEARTBEAT);
    publish(true);
  };
  start();
})();
'

# Who listens on DEVTOOLS_PORT: none, own (ss names the process, which it does only for this uid's), or foreign.
export def listener-owner [port: int]: nothing -> string {
    assert ($port > 0) $"listener-owner: ($port) is no port"
    assert ($port < 65536) $"listener-owner: ($port) is no port"
    let r = ^ss -ltnpH $"sport = :($port)" | complete
    if $r.exit_code != 0 { error make {msg: $"fluxer-voice: ss failed: ($r.stderr | str trim)"} }
    let rows = $r.stdout | lines | where { $in | str trim | is-not-empty }
    if ($rows | is-empty) { return "none" }
    if ($rows | all { $in =~ 'users:\(\(' }) { "own" } else { "foreign" }
}

# Logs why the port is not read, once until the port is free or Fluxer's again, and exits.
def refuse [mark: path, why: string]: nothing -> nothing {
    assert ($why | is-not-empty) "fluxer-voice: refusing without a reason"
    assert ($mark | path dirname | path exists) $"fluxer-voice: no dir for the mark ($mark), the refusal would be logged every time"
    if not ($mark | path exists) {
        print --stderr $"fluxer-voice: ($why), not read"
        touch $mark
    }
    exit $EXIT_REFUSED
}

# Fluxer's page debugger url, null while Fluxer serves none.
def debugger-url [mark: path]: nothing -> any {
    let owner = listener-owner $DEVTOOLS_PORT
    if $owner == foreign { refuse $mark $"127.0.0.1:($DEVTOOLS_PORT) is held by another user's process" }

    if $owner == none {
        rm --force $mark
        return null
    }

    let pages = try { http get --max-time 3sec $"http://127.0.0.1:($DEVTOOLS_PORT)/json/list" } catch { null }
    let page = $pages | default [] | where type == "page" | get --optional 0

    if $page == null { return null }
    let url = $page.webSocketDebuggerUrl? | default ""
    if not ($url | str starts-with $DEBUGGER_PREFIX) { refuse $mark $"its debugger url ($url | to nuon) is not on ($DEBUGGER_PREFIX)" }
    rm --force $mark

    $url
}

# The url once Fluxer serves its page, null when it does not within START_WAIT: Fluxer quit or was never up.
def debugger-url-wait [mark: path]: nothing -> any {
    assert ($PROBE_INTERVAL < $START_WAIT) $"fluxer-voice: a probe every ($PROBE_INTERVAL) looks once in ($START_WAIT)"
    let start = date now
    loop {
        let url = debugger-url $mark
        if $url != null { return $url }
        if (date now) - $start >= $START_WAIT { return null }
        sleep $PROBE_INTERVAL
    }
}

def main [] {
    let runtime = $env.XDG_RUNTIME_DIR
    let state = $runtime | path join $STATE_FILE
    let mark = $runtime | path join $FOREIGN_MARK
    assert ($state != $mark) $"fluxer-voice: the mark would overwrite the widget's ($state)"
    assert ($PAGE_SCRIPT | str contains $"window.($BINDING)\(") $"fluxer-voice: the page script does not call the binding ($BINDING)"
    let url = debugger-url-wait $mark

    if $url == null { return }

    # the binding survives reloads; the new-document script covers later documents, the evaluate the open one
    let init = [
        {id: 1, method: "Runtime.addBinding", params: {name: $BINDING}}
        {id: 2, method: "Page.addScriptToEvaluateOnNewDocument", params: {source: $PAGE_SCRIPT}}
        {id: 3, method: "Runtime.evaluate", params: {expression: $PAGE_SCRIPT}}
    ] | each { to json --raw } | str join "\n"

    assert (($init | lines | length) == 3) "fluxer-voice: websocat sends one line per message, the three commands are not three lines"
    assert (($init | str length) < $FRAME_BYTES) $"fluxer-voice: the page script does not fit websocat's buffer of ($FRAME_BYTES) bytes"
    # -n keeps the socket open after the init lines; it ends when Fluxer closes it
    $"($init)\n" | ^websocat -n -B $FRAME_BYTES --text $url | lines | each {|line|
        let msg = try { $line | from json } catch { null }
        if $msg != null and $msg.method? == "Runtime.bindingCalled" and $msg.params?.name? == $BINDING {
            $msg.params.payload | save-atomic $state
        }
    } | ignore
    '{"inVoice":false}' | save-atomic $state
}
