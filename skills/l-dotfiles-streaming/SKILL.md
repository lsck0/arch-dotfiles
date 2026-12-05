---
name: l-dotfiles-streaming
description: "The OBS setup in configs/creating/obs (Streaming, VirtualCam and Bare collections and profiles, audio tracks, websocket on 4455, obs-mcp, the bar's obs widget, HEAR monitoring) and poking a running Spotify (CDP on 9233) or Discord (BetterDiscord command file). Load when changing or debugging the stream setup or inspecting those live apps."
---

# streaming

## Rules

OBS overwrites its own files, so a few rules keep the repo and the live copies in step.

- OBS saves collection and profile over the live copies on exit. So `dot apply --user creating/obs` refuses while OBS
  runs with changes. Live edits reach the repo through the module's `backup` verb, run by `dot sync`.
- Change a profile on a running OBS with `SetProfileParameter`, so the exit save matches. AdvOut is read each stream
  start.
- The bar's `obs-status.nu` finds captures by input kind, and `Mic/Aux`, `Desktop Audio`, `Game Audio` by name. Renaming
  an input breaks it.
- Private parts live in secrets, see `l-dotfiles-secrets-access`. The Streaming collection is in
  `keys/obs/Streaming.json`, because widget urls carry tokens. The stream art is in `state/obs/`, referenced by absolute
  path. That covers overlays, PNGTuber gifs, badges and `.kra` sources. The public module holds no art.

## Collections and profiles

There are three collections, each with its profile. OBS does not pair them, so pick both.

| collection   | profile    | source                                    |
| ------------ | ---------- | ----------------------------------------- |
| `Streaming`  | Streaming  | `configs/secrets/keys/obs/Streaming.json` |
| `VirtualCam` | VirtualCam | `config/scenes/VirtualCam.json`           |
| `Bare`       | Recording  | `config/scenes/Bare.json`                 |

Streaming is used as is, except the mic takes the `mic` option. VirtualCam has `Desktop`, `Webcam` and `Cam top left`
plus the other corners, with the cam a quarter wide, and no audio. `Webcam` is v4l2, option `webcam`, MJPG 1080p30. Bare
has `Desktop` with Desktop Audio, Game Audio and Mic/Aux.

- Every `config/scenes/*.json` is a collection, and a new one is a new file. `scene-render --machine` scales positions
  from its `resolution` to the canvas and fills `AuxAudioDevice1` and every `v4l2_input`. `scene-back` reverses it,
  minus the portal `RestoreToken`. Per machine copies live in `config/scenes/<hostname>/<name>.json`, made by
  `host-seed`, preferred by apply and written by the backup.
- Profiles live in `config/profiles/<name>/`, as `basic.ini` with `@KEY@` placeholders filled by `mod.nu`.
- VirtualCam is capped at 720p by option `virtualcam_height`. 4k YUYV is about 500 MB/s.
- Streaming outputs the full canvas and scales only the stream to `STREAM_RES`. That is at most `stream_height`, 1080,
  with lanczos `RescaleFilter=4`. `streamEncoder.json` sets 6000 kbps CBR, keyint 2.
- Recording uses the `record_encoder` option, AV1 on vaapi, else h264 via vaapi, nvenc or x264. It records CQP 18,
  hybrid mp4. A 60 s replay buffer is on in the Recording and VirtualCam profiles and off in Streaming, set by `RecRB`
  and `RecRBTime`.
- Tracks are the `mixers` bitmask. 1 is the full mix, 2 mic, 3 apps without mic, 4 Twitch VOD, which is all but Spotify.
  Recordings take 1 to 3 with `RecTracks=7`.
- PNGTuber Plus runs under `obs-gamecapture` for obs-vkcapture, set in
  `configs/gaming/steam/scripts/steam-launch-options.nu`.

## Hearing the stream

HEAR lets Luca listen to what the stream hears.

HEAR in the mixer, `qs ipc -p ~/.config/quickshell call obs toggleListen` and `scripts/toggles/toggle-obs-listen.nu`
switch every track-1 input between monitor-and-output and none. The state is always read from OBS's live
`GetInputAudioMonitorType` and `GetInputAudioTracks`, never remembered. A collection can arrive with monitoring on,
which plays the app twice. The toggle also sets `dot.obs-listen` on the default metadata, which mutes the per-app
loopbacks of `configs/desktop/pipewire`. It shows every `<name> For Me` scene item while off and hides it while on, so
an alert is heard once. The bar runs the toggle's `reconcile` on connect. App captures tap the app's own stream, so
system faders do not change what OBS hears.

## Inspect a running OBS

A running OBS answers obs-websocket v5 on `ws://127.0.0.1:4455`.

The password is `server_password` in `~/.config/obs-studio/plugin_config/obs-websocket/config.json`. Auth works like
this.

```
secret = base64(sha256(password + salt))
auth = base64(sha256(secret + challenge))
```

`salt` and `challenge` come from Hello, op 0, and `auth` is sent in Identify, op 1. `obs-mcp` does this.
`configs/desktop/quickshell/config/plugins/bar/widgets/obs-status.nu` is a websocat client to copy. An edit to it needs
`dot apply desktop/quickshell`. The running helper keeps its old code until OBS or the shell restarts, see
`l-dotfiles-quickshell-dev`. Both are live apps, so ask Luca before restarting either.

## Spotify

Spotify runs with CDP on `--remote-debugging-port=9233`, `DEVTOOLS_PORT` in
`configs/socials/spotify/scripts/spotify-reload.nu`.

```bash
curl -s http://127.0.0.1:9233/json/list | jq -r '.[] | "\(.type) \(.url) \(.webSocketDebuggerUrl)"'
echo '{"id":1,"method":"Runtime.evaluate","params":{"expression":"document.title"}}' | websocat -n1 <webSocketDebuggerUrl>
```

## Discord

Discord has no CDP, so a plugin bridges it through two files.

`configs/socials/discord/config/plugins/QuickshellVoiceStatus.plugin.js` writes voice state to
`$XDG_RUNTIME_DIR/quickshell-discord-voice.json`. It runs JSON lines `{"cmd": ...}` from
`$XDG_RUNTIME_DIR/quickshell-discord-cmd`, unlinked on read, so write a temp file and `mv` it. The commands are
`toggleSelfMute`, `toggleSelfDeaf` and `disconnect`. It reports a running `obs` as a streamer tool, which turns on
Streamer Mode and with it Discord's Twitch live check.
