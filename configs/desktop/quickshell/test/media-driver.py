# The media path end to end, run by desktop.test.nu inside a private session bus and runtime dir, offline:
# media-driver.py <shell tree> <work dir> <playback|selection|covers>. Fake MPRIS players drive a copy of the shell
# (MediaState, the bar's Media widget, the lock's media line) under an offscreen quickshell; each scenario checks what the
# bar and the lock show, and the accent the media surfaces take from a generated cover. The copy takes the hover panel
# stub desktop.test.nu wrote into the work dir, shortens the pause linger and fetches remote art through a stub that
# serves one local image. The shell's log lands in <work dir>/quickshell.log, where desktop.test.nu reads QML errors.

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time

import dbus
import dbus.mainloop.glib
import dbus.service
from gi.repository import GLib

TREE, WORK, GROUP = sys.argv[1:]
LINGER_MS = 500
# how long a state must hold unchanged to count as kept: any flip comes on the next event, well inside it
HOLD_S = 0.5
# Colors.qml's accent with no colors.json, and a cover colour readable as is on its background
THEME_ACCENT = "#39bae6"
ART_ORANGE = "#FF8000"
# colourless covers main makes: a missing file logs a load warning, late enough to land in a later scenario
COVER_A, COVER_B, PBI_ARTWORK = (f"file://{WORK}/{name}.png" for name in ("cover-a", "cover-b", "pbi-artwork"))
# an upper bound on reaching a state, never a wait: generous for a loaded machine, and a pass costs no more
SETTLE_S = 20.0
# a state counts once the shell has logged nothing for this long: a binding chain passes through half-updated states
QUIET_S = 0.01
# how long a state that already holds before its step is watched, so a wrong flip the step causes still shows
WATCH_S = 0.05
MPRIS = "org.mpris.MediaPlayer2"
PLAYER = MPRIS + ".Player"
PROPS = "org.freedesktop.DBus.Properties"
OBJ = "/org/mpris/MediaPlayer2"
# the art fetch stub's time per fetch: long enough that a fetch is still running when the players move on
FETCH_DELAY_S = 0.3
# MprisPlaybackState as the shell prints it
STATUS = {"Stopped": 0, "Playing": 1, "Paused": 2}

SHELL = """import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import qs.Commons
import "plugins/bar/widgets"

ShellRoot {
  id: shell
  Item {
    Media { id: media }
    LockMedia { id: lock }
  }

  IpcHandler {
    target: "harness"
    function pin(bus: string): void { MediaState.pinnedPlayer = bus }
  }

  readonly property string state: JSON.stringify({
    // every player the shell knows, noise too, so the driver steps only once the shell caught up
    seen: (Mpris.players ? Mpris.players.values : []).map(p => p.dbusName + "=" + p.playbackState),
    players: MediaState.players.map(p => p.dbusName + "=" + p.playbackState),
    player: MediaState.player ? MediaState.player.dbusName : "",
    pinned: MediaState.pinnedPlayer,
    shown: media.visible,
    playing: media.playing,
    line: media.line,
    title: media.title,
    artist: media.artist,
    album: media.album,
    artUrl: media.artUrl,
    artSource: MediaState.artSource,
    lock: lock.mediaText,
    artAccent: MediaState.artAccent ? MediaState.artAccent.toString() : "",
    accent: MediaState.accent.toString(),
    themeAccent: Colors.accent.toString()
  })
  onStateChanged: console.log("STATE " + state)
  Component.onCompleted: console.log("STATE " + state)
}
"""


def build(src, out, fetch, hover):
    """A copy of the tree with window types stubbed, the linger shortened, the network gate open, fetch in place of
    curl and the lock's media properties lifted out of Lock.qml into a plain QtObject."""
    assert os.path.isfile(os.path.join(src, "shell.qml")), f"build: {src} is no shell tree"
    assert os.path.isfile(hover), f"build: desktop.test.nu left no hover panel stub at {hover}"
    assert os.access(fetch, os.X_OK), f"build: {fetch} cannot run, every remote cover would stay empty"
    shutil.rmtree(out, ignore_errors=True)
    shutil.copytree(src, out)
    shutil.copyfile(hover, os.path.join(out, "Ui/HoverPanel.qml"))

    media_path = os.path.join(out, "plugins/bar/widgets/Media.qml")
    media = open(media_path).read()
    assert LINGER_MS < 30000, f"build: {LINGER_MS} ms shortens nothing"
    media, n = re.subn(r"(id: lingerTimer\s+interval: )30000", r"\g<1>%d" % LINGER_MS, media)
    assert n == 1, "Media.qml: lingerTimer interval not found"
    open(media_path, "w").write(media)

    state_path = os.path.join(out, "Commons/MediaState.qml")
    state = open(state_path).read()
    state, n = re.subn(r"curl -sfL", fetch, state)
    assert n == 1, "MediaState.qml: art fetch not found"
    state, n = re.subn(r"(?s)(readonly property string artFetchCheck: ).*?(\n  readonly)", r'\1"true"\2', state)
    assert n == 1, "MediaState.qml: art fetch check not found"
    open(state_path, "w").write(state)

    lock = open(os.path.join(out, "plugins/lock/Lock.qml")).read()
    m = re.search(
        r"(?ms)^  readonly property var player: \{.*?^  \}\n(?:  readonly property string media\w+:[^\n]*\n)+", lock
    )
    assert m and "mediaText" in m.group(0), "Lock.qml: player and mediaText not found"

    lock_path = os.path.join(out, "plugins/bar/widgets/LockMedia.qml")
    assert not os.path.exists(lock_path), "build: the tree has a LockMedia.qml of its own"
    with open(lock_path, "w") as f:
        f.write(
            "import QtQuick\nimport Quickshell.Services.Mpris\nimport qs.Commons\n\nQtObject {\n  id: root\n"
            + m.group(0)
            + "}\n"
        )

    with open(os.path.join(out, "shell.qml"), "w") as f:
        f.write(SHELL)


def variant(v):
    assert v is not None, "variant: D-Bus has no null"
    if type(v).__module__ in ("dbus", "_dbus_bindings") or isinstance(v, dbus.Dictionary):
        return v
    if isinstance(v, bool):
        return dbus.Boolean(v)
    if isinstance(v, int):
        return dbus.Int64(v)
    if isinstance(v, float):
        return dbus.Double(v)
    if isinstance(v, list):
        assert all(isinstance(item, str) for item in v), f"variant: not a list of strings: {v}"
        return dbus.Array(v, signature="s")
    return dbus.String(v)


class FakePlayer(dbus.service.Object):
    """One MPRIS player on its own connection, so each has its own bus name and object."""

    def __init__(self, address, name, identity, status="Paused", meta=None, desktop=""):
        assert not name.startswith(MPRIS), f"FakePlayer: {name} already carries the prefix"
        assert status in STATUS, f"FakePlayer: MPRIS knows no status {status}"
        assert identity, f"FakePlayer: {name} without an identity cannot be told from noise"
        self.conn = dbus.bus.BusConnection(address)
        self.name = MPRIS + "." + name
        self.bus_name = dbus.service.BusName(self.name, bus=self.conn)
        owner = self.conn.get_name_owner(self.name)
        assert owner == self.conn.get_unique_name(), f"FakePlayer: {self.name} belongs to {owner}"

        self.root = {
            "Identity": identity,
            "DesktopEntry": desktop,
            "CanQuit": True,
            "CanRaise": False,
            "HasTrackList": False,
            "SupportedUriSchemes": dbus.Array([], signature="s"),
            "SupportedMimeTypes": dbus.Array([], signature="s"),
        }

        self.player = {
            "PlaybackStatus": status,
            "Metadata": self.metadata(meta or {}),
            "Position": dbus.Int64(0),
            "Rate": 1.0,
            "MinimumRate": 1.0,
            "MaximumRate": 1.0,
            "Volume": 1.0,
            "CanGoNext": True,
            "CanGoPrevious": True,
            "CanPlay": True,
            "CanPause": True,
            "CanSeek": True,
            "CanControl": True,
            "LoopStatus": "None",
            "Shuffle": False,
        }

        self.calls = []
        super().__init__(self.conn, OBJ)

    @staticmethod
    def metadata(meta):
        bare = [k for k in meta if ":" not in k]
        assert not meta or "mpris:trackid" in meta, "metadata: MPRIS wants a track id with every track"
        assert not bare, f"metadata: keys without their namespace: {bare}"
        return dbus.Dictionary({k: variant(v) for k, v in meta.items()}, signature="sv")

    def props(self, iface):
        assert iface in (MPRIS, PLAYER), f"props: a player has no {iface}"
        return self.root if iface == MPRIS else self.player

    def update(self, **changes):
        assert changes, f"update: nothing changes on {self.name}"
        assert changes.keys() <= self.player.keys(), (
            f"update: no such properties: {changes.keys() - self.player.keys()}"
        )
        assert changes.get("PlaybackStatus", "Playing") in STATUS, f"update: no status {changes['PlaybackStatus']}"
        if "Metadata" in changes:
            changes["Metadata"] = self.metadata(changes["Metadata"])
        self.player.update(changes)
        self.PropertiesChanged(PLAYER, {k: variant(v) for k, v in changes.items()}, [])

    def close(self):
        assert self.bus_name is not None, f"close: {self.name} is closed already"
        self.remove_from_connection()
        self.bus_name = None
        self.conn.close()

    @dbus.service.method(PROPS, in_signature="ss", out_signature="v")
    def Get(self, iface, prop):
        assert prop in self.props(iface), f"Get: the shell reads {iface}.{prop}, no player here has it"
        return variant(self.props(iface)[prop])

    @dbus.service.method(PROPS, in_signature="s", out_signature="a{sv}")
    def GetAll(self, iface):
        return {k: variant(v) for k, v in self.props(iface).items()}

    @dbus.service.method(PROPS, in_signature="ssv")
    def Set(self, iface, prop, value):
        assert prop in ("Rate", "Volume", "LoopStatus", "Shuffle"), f"Set: MPRIS has {prop} read only"
        self.calls.append("Set " + prop)
        self.props(iface)[prop] = value
        self.PropertiesChanged(iface, {prop: value}, [])

    @dbus.service.signal(PROPS, signature="sa{sv}as")
    def PropertiesChanged(self, iface, changed, invalidated):
        assert changed.keys() <= self.props(iface).keys(), f"PropertiesChanged: not on {iface}: {list(changed)}"
        assert not invalidated, f"PropertiesChanged: the new value is known, send it: {invalidated}"

    @dbus.service.method(MPRIS)
    def Raise(self):
        assert self.root["CanRaise"], f"Raise: {self.name} says it cannot"
        self.calls.append("Raise")

    @dbus.service.method(MPRIS)
    def Quit(self):
        assert self.root["CanQuit"], f"Quit: {self.name} says it cannot"
        self.calls.append("Quit")

    def transport(self, name, status=None):
        assert self.player["CanControl"], f"{name}: {self.name} says it takes no control"
        assert status is None or status in STATUS, f"{name}: MPRIS knows no status {status}"
        self.calls.append(name)
        if status:
            self.update(PlaybackStatus=status)

    @dbus.service.method(PLAYER)
    def PlayPause(self):
        assert self.player["CanPause"], f"PlayPause: {self.name} says it cannot pause"
        self.transport("PlayPause", "Paused" if self.player["PlaybackStatus"] == "Playing" else "Playing")

    @dbus.service.method(PLAYER)
    def Play(self):
        assert self.player["CanPlay"], f"Play: {self.name} has nothing to play"
        self.transport("Play", "Playing")

    @dbus.service.method(PLAYER)
    def Pause(self):
        self.transport("Pause", "Paused")

    @dbus.service.method(PLAYER)
    def Stop(self):
        self.transport("Stop", "Stopped")

    @dbus.service.method(PLAYER)
    def Next(self):
        assert self.player["CanGoNext"], f"Next: {self.name} has no next track"
        self.transport("Next")

    @dbus.service.method(PLAYER)
    def Previous(self):
        assert self.player["CanGoPrevious"], f"Previous: {self.name} has no track before"
        self.transport("Previous")

    @dbus.service.method(PLAYER, in_signature="x")
    def Seek(self, offset):
        assert self.player["CanSeek"], f"Seek: {self.name} says it cannot"
        assert offset != 0, f"Seek: {self.name} asked to stay where it is"
        self.transport("Seek")

    @dbus.service.method(PLAYER, in_signature="ox")
    def SetPosition(self, track, position):
        current = self.player["Metadata"].get("mpris:trackid")
        assert track == current, f"SetPosition: for {track}, {current} is playing"
        assert position >= 0, f"SetPosition: {position} us is before the track"
        self.transport("SetPosition")

    @dbus.service.method(PLAYER, in_signature="s")
    def OpenUri(self, uri):
        schemes = self.root["SupportedUriSchemes"]
        assert uri.partition(":")[0] in schemes, f"OpenUri: {uri} is none of {list(schemes)}"
        self.transport("OpenUri")


class Harness:
    def __init__(self, shell_dir):
        self.shell_dir = shell_dir
        self.address = os.environ["DBUS_SESSION_BUS_ADDRESS"]
        assert os.environ["XDG_RUNTIME_DIR"] in self.address, f"Harness: {self.address} is not the test's own bus"
        assert os.path.isfile(os.path.join(shell_dir, "shell.qml")), f"Harness: no shell in {shell_dir}"

        self.players = {}
        self.log = []
        self.partial = b""
        self.exited = False
        self.state = None
        self.failures = []

        self.qs = subprocess.Popen(
            ["quickshell", "--no-color", "-p", shell_dir],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )

        GLib.unix_fd_add_full(
            GLib.PRIORITY_DEFAULT, self.qs.stdout.fileno(), GLib.IOCondition.IN | GLib.IOCondition.HUP, self.read
        )

    def read(self, fd, _condition):
        assert fd == self.qs.stdout.fileno(), f"read: woken for fd {fd}, not the shell's output"
        assert not self.exited, "read: woken after the end of the shell's output"
        data = os.read(fd, 65536)
        *lines, self.partial = (self.partial + data).split(b"\n")

        for line in lines:
            self.log.append(line.decode(errors="replace"))
            m = re.search(r"STATE (\{.*\})$", self.log[-1])
            if m:
                self.state = json.loads(m.group(1))

        self.exited = not data
        return not self.exited

    def pump(self, seconds, until=lambda: False):
        """serve the players and read the shell until `until` holds, at most `seconds`; whether it held"""
        expired = []
        timer = GLib.timeout_add(max(0, round(seconds * 1000)), lambda: expired.append(True))

        while not (held := until()) and not expired:
            GLib.MainContext.default().iteration(True)
            if self.exited:
                raise SystemExit("quickshell exited:\n" + "\n".join(self.log[-40:]))

        # an expired timer is gone already: its callback returned None
        if not expired:
            GLib.source_remove(timer)
        assert held or expired, f"pump: gave up before its {seconds} s"
        return held

    def wait(self, pred, seconds=SETTLE_S):
        assert seconds > QUIET_S, f"wait: {seconds} s is never quiet"
        end = time.monotonic() + seconds

        def met():
            return self.state is not None and pred(self.state)

        if met():
            self.pump(WATCH_S)
        while self.pump(end - time.monotonic(), met):
            if self.quiet():
                assert met(), "wait: the state left while the shell logged nothing"
                return True
        return False

    def quiet(self):
        assert QUIET_S < WATCH_S, f"quiet: {QUIET_S} s outlasts the watch of {WATCH_S} s"
        lines = len(self.log)
        return not self.pump(QUIET_S, lambda: len(self.log) > lines)

    def seen(self, name, status):
        """wait until the shell knows the player in that status: the start order and the list order follow the order
        the shell sees players in, not the order they joined the bus"""
        assert name in self.players, f"seen: {name} never joined the bus"
        key = MPRIS + "." + name + "=" + str(STATUS[status])
        if not self.wait(lambda s: key in s["seen"]):
            self.fail("shell sees " + key, key, self.state and self.state["seen"])

    def add(self, name, identity, status="Paused", meta=None, desktop=""):
        assert name not in self.players, f"add: {name} plays already"
        self.players[name] = FakePlayer(self.address, name, identity, status, meta, desktop)
        self.seen(name, status)
        pressed = self.players[name].calls
        assert not pressed, f"add: the shell pressed {pressed} on {name}, which only joined"
        return self.players[name]

    def status(self, name, status):
        before = self.players[name].player["PlaybackStatus"]
        assert before != status, f"status: {name} is {status} already, the shell has nothing to follow"
        self.players[name].update(PlaybackStatus=status)
        self.seen(name, status)

    def remove(self, name):
        assert name in self.players, f"remove: {name} never joined the bus"
        self.players.pop(name).close()

    def clear(self):
        assert self.state is not None, "clear: the shell has shown no state yet"
        for name in list(self.players):
            self.remove(name)
        if self.state["pinned"]:
            self.ipc("harness", "pin", "")
        if not self.wait(
            lambda s: not s["seen"] and not s["players"] and not s["shown"] and not s["pinned"],
            LINGER_MS / 1000 + SETTLE_S,
        ):
            self.fail("reset", "no players, hidden", self.state)

    def ipc(self, target, fn, *args):
        assert self.qs.poll() is None, f"ipc: {target}.{fn}: the shell is gone"
        r = subprocess.run(
            ["quickshell", "ipc", "-p", self.shell_dir, "call", target, fn, *args],
            capture_output=True,
            text=True,
            timeout=10,
        )
        assert r.returncode == 0, f"ipc: {target}.{fn}: {r.stderr.strip()}"
        return r.stdout.strip()

    def fail(self, scenario, expected, actual):
        assert scenario, "fail: a failure without its scenario"
        self.failures.append((scenario, expected, actual))
        print(f"FAIL {scenario}\n  expected: {expected}\n  actual:   {json.dumps(actual)}", flush=True)

    def expect(self, scenario, seconds=SETTLE_S, **want):
        assert want, f"expect: {scenario}: nothing to check"
        assert self.state is not None, f"expect: {scenario}: before the shell's first state"
        assert want.keys() <= self.state.keys(), f"expect: {scenario}: never shown: {want.keys() - self.state.keys()}"
        ok = self.wait(lambda s: all(s.get(k) == v for k, v in want.items()), seconds)

        if not ok:
            self.fail(scenario, want, {k: self.state.get(k) for k in want} if self.state else None)
            return False

        print(f"ok   {scenario}", flush=True)
        return True

    def hold(self, scenario, seconds, since=None, **want):
        """want holds for the whole window, not just once; with since, the window ends seconds after that moment"""
        assert want, f"hold: {scenario}: nothing to check"
        assert since is None or since <= time.monotonic(), f"hold: {scenario}: counts from the future"
        assert want.keys() <= self.state.keys(), f"hold: {scenario}: never shown: {want.keys() - self.state.keys()}"
        end = (since if since is not None else time.monotonic()) + seconds

        assert end > time.monotonic(), f"hold: {scenario}: its {seconds} s are over, nothing was watched"
        if self.pump(end - time.monotonic(), lambda: any(self.state.get(k) != v for k, v in want.items())):
            self.fail(scenario, want, {k: self.state.get(k) for k in want})
            return False

        print(f"ok   {scenario}", flush=True)
        return True


SONG = {
    "mpris:trackid": dbus.ObjectPath("/track/1"),
    "xesam:title": "Song A",
    "xesam:artist": ["Artist A"],
    "xesam:album": "Album A",
    "mpris:length": dbus.Int64(200_000_000),
    "mpris:artUrl": COVER_A,
}
YT = "https://www.youtube.com/watch?v=oYmREV6m-Fg"
FIREFOX = {
    "mpris:trackid": dbus.ObjectPath("/org/mpris/MediaPlayer2/firefox"),
    "xesam:title": "The Video - YouTube",
    "xesam:album": "",
    "xesam:artist": [""],
    "xesam:url": YT,
    "mpris:length": dbus.Int64(2641000000),
}
PBI = {
    "kde:pid": dbus.Int32(4857),
    "mpris:artUrl": PBI_ARTWORK,
    "mpris:length": dbus.Int64(2641071766),
    "mpris:trackid": dbus.ObjectPath("/org/kde/plasma/browser_integration/1337"),
    "xesam:artist": ["The Channel"],
    "xesam:title": "The Video",
    "xesam:url": YT,
}
SPOTIFY = {
    "mpris:trackid": dbus.String("/com/spotify/track/3OFYm7iUGkfejfsgKXfjdb"),
    "mpris:length": dbus.UInt64(174371000),
    "mpris:artUrl": "https://i.scdn.co/image/ab67616d0000b273c6109595f9a6434df44bc724",
    "xesam:album": "Rehab (Bonus Tracks Version)",
    "xesam:albumArtist": ["Electric Callboy"],
    "xesam:artist": ["Electric Callboy"],
    "xesam:autoRating": dbus.Double(0.4),
    "xesam:discNumber": dbus.Int32(1),
    "xesam:title": "Supernova",
    "xesam:trackNumber": dbus.Int32(3),
    "xesam:url": "https://open.spotify.com/track/3OFYm7iUGkfejfsgKXfjdb",
}


# a YouTube tab as Firefox and its plasma-browser-integration twin report it: neither has art
YT_LIST = "https://www.youtube.com/watch?v=gLRWgxnOW84&list=RD1G1tQcbcAvw&index=3"
YT_LIST_THUMB = "https://i.ytimg.com/vi/gLRWgxnOW84/mqdefault.jpg"
FIREFOX_BARE = {
    "mpris:trackid": dbus.ObjectPath("/org/mpris/MediaPlayer2/firefox"),
    "xesam:title": "Mirrors - YouTube",
    "xesam:album": "",
    "xesam:artist": [""],
    "xesam:url": YT_LIST,
}
PBI_BARE = {
    "kde:pid": dbus.Int32(4857),
    "mpris:length": dbus.Int64(215000000),
    "mpris:trackid": dbus.ObjectPath("/org/kde/plasma/browser_integration/1337"),
    "xesam:artist": ["Electric Callboy"],
    "xesam:title": "Mirrors",
    "xesam:url": YT_LIST,
}


def song(title, artist, **extra):
    assert all(":" in key for key in extra), f"song: keys without their namespace: {list(extra)}"
    assert title != SONG["xesam:title"], f"song: {title} is the song it should differ from"
    return {**SONG, "xesam:title": title, "xesam:artist": [artist], **extra}


def cover(name, color):
    assert re.fullmatch(r"#[0-9A-Fa-f]{6}", color), f"cover: magick may read {color} as a name"
    path = os.path.join(WORK, name + ".png")
    subprocess.run(["magick", "-size", "64x64", "xc:" + color, path], check=True)
    assert os.path.getsize(path) > 0, f"cover: {path} is empty"
    return "file://" + path


def fetch_stub():
    """a curl stand-in that writes one local image to its -o file, whatever the url"""
    image = cover("fetched", "#3060FF")[len("file://") :]
    path = os.path.join(WORK, "fetch")
    assert "'" not in image, f"fetch_stub: {image} ends the quotes it stands in"
    assert FETCH_DELAY_S < SETTLE_S, f"fetch_stub: a cover takes {FETCH_DELAY_S} s, a state is given {SETTLE_S} s"

    with open(path, "w") as f:
        f.write(f"""#!/bin/sh
out=
while [ $# -gt 0 ]; do [ "$1" = -o ] && {{ out=$2; shift; }}; shift; done
sleep {FETCH_DELAY_S}
cp -- '{image}' "$out"
""")

    os.chmod(path, 0o755)
    return path


def cached(url):
    assert url.startswith("https://"), f"cached: {url} is never fetched"
    return "file://" + os.environ["XDG_RUNTIME_DIR"] + "/quickshell-mediaart/" + hashlib.md5(url.encode()).hexdigest()


def art_warnings(h, since):
    assert since <= len(h.log), f"art_warnings: line {since} of {len(h.log)}"
    return [l for l in h.log[since:] if "Media.qml" in l and "Cannot open" in l]


def art_sources_invalid(log):
    """every art source the Image was handed in the whole run that is neither empty nor a local file: a bare file url
    or a remote one fetched past the network gate"""
    assert any("STATE {" in line for line in log), "art_sources_invalid: no state in the log, nothing was checked"
    sources = (json.loads(m.group(1))["artSource"] for m in (re.search(r"STATE (\{.*\})$", l) for l in log) if m)
    return sorted({s for s in sources if s and not re.match(r"^file:///.*[^/]$", s)})


def youtube_twins(h):
    """the thumbnail stands in for a YouTube tab's missing art, with and without its plasma-browser-integration twin,
    and the Image never gets a bare file url"""
    video = re.search(r"[?&]v=([\w-]+)", YT_LIST).group(1)
    assert f"/{video}/" in YT_LIST_THUMB, f"youtube_twins: the thumbnail is not of {video}"
    assert PBI_BARE["xesam:url"] == FIREFOX_BARE["xesam:url"], "youtube_twins: two videos are no twins"
    for bare in (FIREFOX_BARE, PBI_BARE):
        assert "mpris:artUrl" not in bare, "youtube_twins: a twin with art needs no thumbnail"
    since = len(h.log)
    thumb = cached(YT_LIST_THUMB)

    h.clear()
    h.add("spotify", "Spotify", "Paused", SPOTIFY, "spotify")
    h.add("firefox.instance_1_12489", "Mozilla Firefox", "Playing", FIREFOX_BARE, "firefox")
    h.expect(
        "youtube tab without art: its thumbnail fetched and shown",
        player=MPRIS + ".firefox.instance_1_12489",
        artUrl=YT_LIST_THUMB,
        artSource=thumb,
    )

    h.add("plasma-browser-integration", "Mozilla Firefox", "Playing", PBI_BARE, "firefox")
    h.expect(
        "youtube tab and its pbi twin, both playing, neither with art: the thumbnail",
        player=MPRIS + ".plasma-browser-integration",
        artUrl=YT_LIST_THUMB,
        artSource=thumb,
    )

    h.status("firefox.instance_1_12489", "Paused")
    h.status("plasma-browser-integration", "Paused")
    h.expect("youtube twins both paused: the thumbnail kept", playing=False, artUrl=YT_LIST_THUMB, artSource=thumb)

    h.status("firefox.instance_1_12489", "Playing")
    h.expect(
        "native tab playing, twin paused: the thumbnail",
        player=MPRIS + ".firefox.instance_1_12489",
        artUrl=YT_LIST_THUMB,
        artSource=thumb,
    )
    h.status("plasma-browser-integration", "Playing")
    h.hold("youtube twins playing again: the thumbnail holds", HOLD_S, artSource=thumb)

    h.remove("plasma-browser-integration")
    h.expect("pbi twin gone: the native tab's thumbnail", player=MPRIS + ".firefox.instance_1_12489", artSource=thumb)

    h.players["firefox.instance_1_12489"].update(Metadata={k: v for k, v in FIREFOX_BARE.items() if k != "xesam:url"})
    h.expect("tab between videos, no url: no art", artUrl="", artSource="")
    h.players["firefox.instance_1_12489"].update(Metadata=FIREFOX_BARE)
    h.expect("next video: its thumbnail again", artUrl=YT_LIST_THUMB, artSource=thumb)

    warnings = art_warnings(h, since)
    if warnings:
        h.fail("youtube twins: no art load warnings", "none", warnings)


def playback(h):
    linger = LINGER_MS / 1000
    assert linger * 0.4 > WATCH_S, f"playback: the bar hides within {WATCH_S} s of the end of the lingering check"
    assert PBI["xesam:url"] == FIREFOX["xesam:url"], "playback: two videos are no twins, nothing folds"
    assert COVER_A != COVER_B, "playback: a track change would keep its cover"

    h.expect("nothing: bar hidden, no lock line", players=[], player="", shown=False, lock="")

    h.clear()
    h.add("mpv", "mpv", "Paused", SONG, "mpv")
    h.expect(
        "one paused: chosen but bar hidden, no lock line", player=MPRIS + ".mpv", shown=False, playing=False, lock=""
    )

    h.clear()
    h.add("mpv", "mpv", "Playing", SONG, "mpv")
    h.expect(
        "one playing: bar and lock show the track",
        player=MPRIS + ".mpv",
        shown=True,
        playing=True,
        line="Song A :: Artist A",
        album="Album A",
        artUrl=COVER_A,
        lock="> Artist A :: Song A",
    )

    h.clear()
    h.add("firefox.instance_1_58", "Mozilla firefox", "Playing", FIREFOX, "firefox")
    h.add("plasma-browser-integration", "Mozilla Firefox", "Paused", PBI, "firefox")
    h.expect(
        "firefox playing, pbi twin paused: folded to the playing one",
        players=[MPRIS + ".firefox.instance_1_58=1"],
        player=MPRIS + ".firefox.instance_1_58",
        shown=True,
        playing=True,
        line="The Video - YouTube",
        artUrl="https://i.ytimg.com/vi/oYmREV6m-Fg/mqdefault.jpg",
        lock="> The Video - YouTube",
    )
    h.status("plasma-browser-integration", "Playing")
    h.expect(
        "firefox and pbi twin both playing: the richer twin, lock agrees",
        players=[MPRIS + ".plasma-browser-integration=1"],
        player=MPRIS + ".plasma-browser-integration",
        shown=True,
        line="The Video :: The Channel",
        artUrl=PBI_ARTWORK,
        lock="> The Channel :: The Video",
    )
    h.status("firefox.instance_1_58", "Paused")
    h.status("plasma-browser-integration", "Paused")
    h.expect(
        "firefox and pbi twin both paused: the richer twin, lock empty",
        players=[MPRIS + ".plasma-browser-integration=2"],
        playing=False,
        lock="",
    )

    h.clear()
    h.add(
        "firefox.instance_1_58",
        "Mozilla firefox",
        "Playing",
        {**FIREFOX, "xesam:artist": ["https://www.youtube.com"], "xesam:album": "https://www.youtube.com"},
        "firefox",
    )
    h.expect(
        "tab with its site as artist and album: bar and lock drop it",
        shown=True,
        line="The Video - YouTube",
        artist="",
        album="",
        lock="> The Video - YouTube",
    )

    h.clear()
    h.add("mpv.instance1", "mpv", "Paused", song("First", "One"), "mpv")
    h.add("mpv.instance2", "mpv", "Playing", song("Second", "Two"), "mpv")
    h.expect(
        "two mpv, same identity: both listed, the playing one shown",
        players=[MPRIS + ".mpv.instance1=2", MPRIS + ".mpv.instance2=1"],
        player=MPRIS + ".mpv.instance2",
        shown=True,
        line="Second :: Two",
        lock="> Two :: Second",
    )

    h.clear()
    h.add("mpv", "mpv", "Playing", SONG, "mpv")
    assert h.expect("vanish setup", shown=True), "playback: no player to vanish"
    h.remove("mpv")
    h.expect(
        "player vanishing while shown: bar hidden at once, lock empty",
        players=[],
        player="",
        shown=False,
        line="",
        lock="",
    )

    h.clear()
    h.add("mpv", "mpv", "Paused", song("Left Open", "Idle"), "mpv")
    h.add("spotify", "Spotify", "Playing", SPOTIFY, "spotify")
    assert h.expect("vanish-other setup", player=MPRIS + ".spotify", shown=True), (
        "playback: spotify is not the one shown"
    )
    h.remove("spotify")
    h.expect(
        "playing player vanishing, a paused one left: falls back to the paused one",
        player=MPRIS + ".mpv",
        playing=False,
        lock="",
    )
    h.expect("... then hides after the linger", shown=False, seconds=linger + SETTLE_S)

    h.clear()
    h.add("mpv", "mpv", "Playing", song("Older", "Mpv"), "mpv")
    h.add("spotify", "Spotify", "Playing", SPOTIFY, "spotify")
    later = h.expect("two-playing setup: the later starter shown", player=MPRIS + ".spotify")
    assert later, "playback: pausing spotify would switch nothing"
    h.status("spotify", "Paused")
    h.expect(
        "shown one paused while another plays: switches to the playing one",
        player=MPRIS + ".mpv",
        playing=True,
        line="Older :: Mpv",
    )

    h.clear()
    h.add("mpv", "mpv", "Playing", SONG, "mpv")
    assert h.expect("pause setup", shown=True), "playback: a hidden bar cannot linger"
    paused = time.monotonic()
    h.status("mpv", "Paused")
    h.expect("playing to paused: lock line gone at once", playing=False, lock="")

    # measured from the pause, which the linger also counts from, so a slow step above never runs the window past it
    h.hold("playing to paused: bar lingers", linger * 0.6, since=paused, shown=True, line="Song A :: Artist A")
    h.expect("playing to paused: bar hides after the linger", shown=False, seconds=linger + SETTLE_S)

    h.status("mpv", "Playing")
    h.expect("paused to playing again: shown", shown=True, lock="> Artist A :: Song A")

    h.clear()
    h.add("mpv", "mpv", "Playing", SONG, "mpv")
    assert h.expect("track setup", shown=True), "playback: no track to change"
    h.players["mpv"].update(Metadata=song("Song B", "Artist B", **{"mpris:artUrl": COVER_B, "xesam:album": "Album B"}))
    h.expect(
        "track change: bar and lock follow",
        line="Song B :: Artist B",
        album="Album B",
        artUrl=COVER_B,
        lock="> Artist B :: Song B",
    )

    h.clear()
    h.add("spotify", "Spotify", "Playing", SPOTIFY, "spotify")
    h.expect(
        "spotify metadata: string trackid, uint64 length",
        shown=True,
        line="Supernova :: Electric Callboy",
        album="Rehab (Bonus Tracks Version)",
        artUrl="https://i.scdn.co/image/ab67616d0000b273c6109595f9a6434df44bc724",
        lock="> Electric Callboy :: Supernova",
    )
    h.add("playerctld", "Spotify", "Playing", SPOTIFY, "spotify")
    h.expect("playerctld proxy ignored by the bar", players=[MPRIS + ".spotify=1"], player=MPRIS + ".spotify")

    h.clear()
    h.add("mpv", "mpv", "Playing", SONG, "mpv")
    assert h.expect("media key setup", shown=True), "playback: the media key has no player"
    out = h.ipc("media", "playPause")
    h.expect("media key pauses the shown player", playing=False, lock="")
    if "media-pause" not in out:
        h.fail("media key osd payload", "media-pause icon", out)

    h.clear()
    h.add("mpv", "mpv", "Paused", song("Title Only", ""), "mpv")
    h.status("mpv", "Playing")
    h.expect("title without artist: no separator", line="Title Only", lock="> Title Only")

    h.clear()
    h.add("vlc", "VLC media player", "Playing", {"mpris:trackid": dbus.ObjectPath("/t/1")}, "vlc")
    h.expect("no title: bar names the player, lock empty", shown=True, line="VLC media player", lock="")
    h.status("vlc", "Paused")
    h.expect("no title and paused: dropped as noise", players=[], player="")


def selection(h):
    """the shown player: pinned, else the playing one that started last, else the one shown before, else the one that
    played last; noise never listed"""
    h.clear()
    h.add("spotify", "Spotify", "Playing", SPOTIFY, "spotify")
    h.add("mpv", "mpv", "Paused", song("Later", "Mpv"), "mpv")
    assert h.expect("select setup", player=MPRIS + ".spotify"), "selection: mpv is not the later one"

    h.status("mpv", "Playing")
    h.expect("two playing: the one started last", player=MPRIS + ".mpv", line="Later :: Mpv")

    h.status("spotify", "Paused")
    h.status("spotify", "Playing")
    h.expect("restarted player: shown again", player=MPRIS + ".spotify", line="Supernova :: Electric Callboy")

    h.status("spotify", "Paused")
    h.expect("shown one paused, the other plays: the playing one", player=MPRIS + ".mpv")

    h.status("mpv", "Paused")
    h.hold("all paused: the last shown kept", HOLD_S, player=MPRIS + ".mpv")

    h.clear()
    h.add("vlc", "VLC media player", "Paused", song("Never Played", "Vlc"), "vlc")
    h.add("mpv", "mpv", "Playing", song("Played", "Mpv"), "mpv")
    assert h.expect("fallback setup", player=MPRIS + ".mpv"), "selection: mpv never played"

    h.status("mpv", "Paused")
    h.add("spotify", "Spotify", "Playing", SPOTIFY, "spotify")
    newcomer = h.expect("fallback setup: newcomer plays", player=MPRIS + ".spotify")
    assert newcomer, "selection: spotify's end would leave the choice as it was"

    h.remove("spotify")
    h.expect(
        "shown player vanishing, all left paused: the one that played last", player=MPRIS + ".mpv", line="Played :: Mpv"
    )

    h.clear()
    h.add("spotify", "Spotify", "Paused", SPOTIFY, "spotify")
    h.add("obs", "OBS Studio", "Playing", song("Browser Source", "Obs"), "com.obsproject.Studio")

    h.add(
        "chromium.instance88469",
        "ZapZap",
        "Stopped",
        {
            "mpris:trackid": dbus.ObjectPath("/org/mpris/MediaPlayer2/TrackList/NoTrack"),
            "xesam:title": "",
            "xesam:artist": [""],
            "mpris:artUrl": "",
            "mpris:length": dbus.Int64(0),
        },
    )

    h.expect(
        "noise: OBS and an idle webview never listed, the paused real player shown",
        players=[MPRIS + ".spotify=2"],
        player=MPRIS + ".spotify",
        playing=False,
        lock="",
    )

    h.players["chromium.instance88469"].update(PlaybackStatus="Playing", Metadata=song("Voice Note", "Chat"))
    h.expect(
        "a webview that starts playing media: listed and shown",
        player=MPRIS + ".chromium.instance88469",
        line="Voice Note :: Chat",
    )

    h.clear()
    h.add("mpv", "mpv", "Playing", song("Pinned Song", "Pin"), "mpv")
    h.add("spotify", "Spotify", "Playing", SPOTIFY, "spotify")
    both = h.expect("pin-playing setup", players=[MPRIS + ".mpv=1", MPRIS + ".spotify=1"])
    assert both, "selection: the pin has no playing player to beat"
    h.ipc("harness", "pin", MPRIS + ".mpv")
    h.expect(
        "pinned player shown over another playing one",
        pinned=MPRIS + ".mpv",
        player=MPRIS + ".mpv",
        shown=True,
        line="Pinned Song :: Pin",
    )
    h.remove("mpv")
    h.expect(
        "pinned player vanishing: pin cleared, the playing one shown",
        pinned="",
        player=MPRIS + ".spotify",
        shown=True,
        line="Supernova :: Electric Callboy",
    )

    h.clear()
    h.add("spotify", "Spotify", "Playing", SPOTIFY, "spotify")
    h.add("mpv", "mpv", "Paused", song("Paused Pin", "Pin"), "mpv")
    h.add("vlc", "VLC media player", "Paused", song("Newcomer", "Vlc"), "vlc")
    paused = h.expect(
        "pin-paused setup",
        player=MPRIS + ".spotify",
        shown=True,
        players=[MPRIS + ".spotify=1", MPRIS + ".mpv=2", MPRIS + ".vlc=2"],
    )
    assert paused, "selection: the pinned player is not the paused one"
    h.ipc("harness", "pin", MPRIS + ".mpv")
    h.expect(
        "paused player pinned while another plays: bar shows the pin, lock the playing one",
        player=MPRIS + ".mpv",
        pinned=MPRIS + ".mpv",
        line="Paused Pin :: Pin",
        lock="> Electric Callboy :: Supernova",
    )

    h.hold("paused pin stays shown past the linger while something plays", LINGER_MS / 1000 + HOLD_S, shown=True)

    h.status("spotify", "Paused")
    h.status("spotify", "Playing")
    h.hold("another player starting: pin kept", HOLD_S, pinned=MPRIS + ".mpv", player=MPRIS + ".mpv")

    h.ipc("harness", "pin", "")
    h.expect("pin clicked off: the playing one shown", pinned="", player=MPRIS + ".spotify")

    h.ipc("harness", "pin", MPRIS + ".vlc")
    h.status("vlc", "Playing")
    h.hold("the pinned player itself starting: pin kept", HOLD_S, pinned=MPRIS + ".vlc", player=MPRIS + ".vlc")


def covers(h):
    """art urls and the accent the media surfaces take from a cover"""
    h.clear()
    meta = dict(SONG)
    del meta["mpris:artUrl"]
    h.add("mpv", "mpv", "Playing", meta, "mpv")
    h.expect("missing art: no art url", shown=True, artUrl="")
    h.players["mpv"].update(Metadata={**meta, "mpris:artUrl": "file:///"})
    h.expect("bare file:/// art: no art url", artUrl="")
    h.players["mpv"].update(Metadata={**meta, "mpris:artUrl": f"file://{WORK}/covers/"})
    h.expect("directory art: no art url", artUrl="")

    # an orange that already clears the stroke and text contrast on the default dark background, so it shows unchanged
    orange = cover("orange", ART_ORANGE)
    black = cover("black", "#000000")
    assert black != orange, "covers: both covers are one file"
    assert ART_ORANGE.lower() != THEME_ACCENT, "covers: the cover's accent looks like the theme's"

    h.clear()
    h.expect("no player: theme accent", artAccent="", accent=THEME_ACCENT, themeAccent=THEME_ACCENT)

    h.add("mpv", "mpv", "Playing", song("Orange", "Cover", **{"mpris:artUrl": orange}), "mpv")
    h.expect(
        "playing with a coloured cover: accent from the art",
        artUrl=orange,
        artAccent=ART_ORANGE.lower(),
        accent=ART_ORANGE.lower(),
    )

    h.status("mpv", "Paused")
    h.expect("paused: back to the theme accent", playing=False, artAccent="", accent=THEME_ACCENT)
    h.status("mpv", "Playing")
    h.expect("playing again: the art accent returns", artAccent=ART_ORANGE.lower(), accent=ART_ORANGE.lower())

    h.players["mpv"].update(Metadata=song("Black", "Cover", **{"mpris:artUrl": black}))
    h.expect("cover without a colour: theme accent", artUrl=black, artAccent="", accent=THEME_ACCENT)
    h.players["mpv"].update(Metadata=song("Orange", "Cover", **{"mpris:artUrl": orange}))
    assert h.expect("art accent setup", artAccent=ART_ORANGE.lower()), "covers: no accent to lose"

    h.players["mpv"].update(Metadata=meta)
    h.expect("track without art: theme accent", artUrl="", artAccent="", accent=THEME_ACCENT)

    youtube_twins(h)


# the scenario groups, each its own run so they go side by side
GROUPS = {"playback": playback, "selection": selection, "covers": covers}


def main():
    assert GROUP in GROUPS, f"main: no group {GROUP}, only {list(GROUPS)}"
    assert os.path.isabs(WORK), f"main: {WORK} depends on the working directory"
    assert SETTLE_S > LINGER_MS / 1000, f"main: the bar lingers {LINGER_MS} ms, a state is given {SETTLE_S} s"
    shell_dir = os.path.join(WORK, "shell")
    for name in ("cover-a", "cover-b", "pbi-artwork"):
        cover(name, "#000000")
    build(TREE, shell_dir, fetch_stub(), os.path.join(WORK, "HoverPanel.qml"))

    dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
    h = Harness(shell_dir)

    try:
        if not h.wait(lambda s: True):
            raise SystemExit("no STATE from quickshell:\n" + "\n".join(h.log[-60:]))
        GROUPS[GROUP](h)
    finally:
        for name in list(h.players):
            h.remove(name)

        h.qs.terminate()

        try:
            h.qs.wait(5)
        except subprocess.TimeoutExpired:
            h.qs.kill()

    assert not h.players, f"main: still on the bus: {list(h.players)}"
    with open(os.path.join(WORK, "quickshell.log"), "w") as f:
        f.write("\n".join(h.log))

    invalid = art_sources_invalid(h.log)
    if invalid:
        h.fail("art source only ever empty or a local file", "none other", invalid)

    print(f"{len(h.failures)} failed")
    sys.exit(1 if h.failures else 0)


if __name__ == "__main__":
    main()
