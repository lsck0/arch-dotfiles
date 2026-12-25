#!/usr/bin/env python3
# BlueZ pairing agent for Commons/BluetoothAgent.qml over JSON lines; python since nushell cannot serve D-Bus objects.

import json
import sys

import gi

gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib  # noqa: E402

try:
    gi.require_version("GioUnix", "2.0")
    from gi.repository import GioUnix  # noqa: E402

    UnixInputStream = GioUnix.InputStream
except ValueError, ImportError:
    UnixInputStream = Gio.UnixInputStream

AGENT_PATH = "/dev/lsck0/quickshell/bluetooth_agent"
BLUEZ = "org.bluez"
AGENT_INTERFACE = "org.bluez.Agent1"
CAPABILITY = "KeyboardDisplay"
# the requests BluetoothAgent.qml shows: bluez waits on an answer to the first ones, the others only show a code
KINDS_ANSWERED = ("pin", "passkey", "confirm", "authorize", "service")
KINDS_SHOWN = ("display-pin", "display-passkey")

INTROSPECTION = """
<node>
  <interface name="org.bluez.Agent1">
    <method name="Release"/>
    <method name="RequestPinCode"><arg type="o" direction="in"/><arg type="s" direction="out"/></method>
    <method name="DisplayPinCode"><arg type="o" direction="in"/><arg type="s" direction="in"/></method>
    <method name="RequestPasskey"><arg type="o" direction="in"/><arg type="u" direction="out"/></method>
    <method name="DisplayPasskey">
      <arg type="o" direction="in"/><arg type="u" direction="in"/><arg type="q" direction="in"/>
    </method>
    <method name="RequestConfirmation"><arg type="o" direction="in"/><arg type="u" direction="in"/></method>
    <method name="RequestAuthorization"><arg type="o" direction="in"/></method>
    <method name="AuthorizeService"><arg type="o" direction="in"/><arg type="s" direction="in"/></method>
    <method name="Cancel"/>
  </interface>
</node>
"""

bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
# id -> (invocation, method): the requests the shell has not answered yet
pending = {}
next_id = 0


def emit(record):
    assert record.get("type"), f"emit: the shell drops a line without a type: {record}"
    assert ("id" in record) == (record["type"] in KINDS_ANSWERED + KINDS_SHOWN), (
        f"emit: only requests have an id: {record}"
    )
    sys.stdout.write(json.dumps(record) + "\n")
    sys.stdout.flush()


def device_name(path):
    assert path.startswith("/"), f"device_name: {path} is no object path"
    try:
        reply = bus.call_sync(
            BLUEZ,
            path,
            "org.freedesktop.DBus.Properties",
            "Get",
            GLib.Variant("(ss)", ("org.bluez.Device1", "Alias")),
            GLib.VariantType("(v)"),
            Gio.DBusCallFlags.NONE,
            2000,
            None,
        )
        return reply.unpack()[0]
    except GLib.Error:
        return path.rsplit("/", 1)[-1].removeprefix("dev_").replace("_", ":")


# The unique name holding org.bluez now: a bluetoothd restart moves it, so it is asked per call (calls are rare).
def bluez_owner():
    try:
        reply = bus.call_sync(
            "org.freedesktop.DBus",
            "/org/freedesktop/DBus",
            "org.freedesktop.DBus",
            "GetNameOwner",
            GLib.Variant("(s)", (BLUEZ,)),
            GLib.VariantType("(s)"),
            Gio.DBusCallFlags.NONE,
            2000,
            None,
        )
    except GLib.Error:
        return None
    owner = reply.unpack()[0]
    assert owner.startswith(":"), f"bluez_owner: {owner} is no unique name, no sender would match it"
    return owner


def reject(invocation, reason="Rejected"):
    assert invocation is not None, "reject: a request nobody waits on"
    assert reason in ("Rejected", "Canceled"), f"reject: bluez knows no error {reason}"
    invocation.return_dbus_error("org.bluez.Error." + reason, reason)


def request(kind, device, invocation=None, passkey=""):
    global next_id
    assert kind in KINDS_ANSWERED + KINDS_SHOWN, f"request: the shell shows no {kind}"
    assert (invocation is not None) == (kind in KINDS_ANSWERED), (
        f"request: {kind}: bluez would wait in vain, or not at all"
    )
    next_id += 1
    assert next_id not in pending, f"request: {next_id} still waits for its answer"
    if invocation is not None:
        pending[next_id] = (invocation, kind)
    emit({"id": next_id, "type": kind, "device": device, "name": device_name(device), "passkey": passkey})


# Only bluetoothd may ask: any other local process could otherwise raise a fake pairing prompt in the shell.
def on_call(_conn, sender, path, iface, method, params, invocation):
    assert sender, "on_call: a call without a sender would pass for bluez while bluetoothd is gone"
    if sender != bluez_owner():
        invocation.return_dbus_error("org.freedesktop.DBus.Error.AccessDenied", "only " + BLUEZ + " calls this agent")
        return
    assert path == AGENT_PATH, f"on_call: {path} is not the agent"
    assert iface == AGENT_INTERFACE, f"on_call: {method} of {iface}"
    args = params.unpack()
    if method == "Release":
        invocation.return_value(None)
    elif method == "Cancel":
        for invoc, _ in pending.values():
            reject(invoc, "Canceled")
        pending.clear()
        emit({"type": "cancel"})
        invocation.return_value(None)
    elif method == "RequestPinCode":
        request("pin", args[0], invocation)
    elif method == "RequestPasskey":
        request("passkey", args[0], invocation)
    elif method == "RequestConfirmation":
        request("confirm", args[0], invocation, "%06d" % args[1])
    elif method == "RequestAuthorization":
        request("authorize", args[0], invocation)
    elif method == "AuthorizeService":
        request("service", args[0], invocation, args[1])
    elif method == "DisplayPinCode":
        request("display-pin", args[0], None, args[1])
        invocation.return_value(None)
    elif method == "DisplayPasskey":
        request("display-passkey", args[0], None, "%06d" % args[1])
        invocation.return_value(None)
    else:
        reject(invocation)


def answer(line):
    try:
        reply = json.loads(line)
        invocation, kind = pending.pop(int(reply["id"]))
    except ValueError, KeyError, TypeError:
        return
    assert kind in KINDS_ANSWERED, f"answer: nobody waits on {kind}"
    if not reply.get("accept"):
        reject(invocation)
    elif kind == "pin":
        invocation.return_value(GLib.Variant("(s)", (str(reply.get("value", "")),)))
    elif kind == "passkey":
        try:
            invocation.return_value(GLib.Variant("(u)", (int(reply.get("value", "")),)))
        except ValueError, OverflowError:
            reject(invocation)
    else:
        invocation.return_value(None)


def on_stdin(stream, result):
    assert stream is stdin, "on_stdin: a line from elsewhere would answer bluez"
    line, _ = stream.read_line_finish_utf8(result)
    if line is None:  # the shell closed the pipe: quit, bluez drops the agent with the bus name
        loop.quit()
        return
    answer(line)
    stream.read_line_async(GLib.PRIORITY_DEFAULT, None, on_stdin)


def register():
    assert registration > 0, "register: bluez would call an object nobody serves"
    assert GLib.Variant.is_object_path(AGENT_PATH), f"register: {AGENT_PATH} is no object path"
    assert CAPABILITY in ("DisplayOnly", "DisplayYesNo", "KeyboardOnly", "NoInputNoOutput", "KeyboardDisplay")
    manager = Gio.DBusProxy.new_sync(
        bus, Gio.DBusProxyFlags.NONE, None, BLUEZ, "/org/bluez", "org.bluez.AgentManager1", None
    )
    manager.call_sync("RegisterAgent", GLib.Variant("(os)", (AGENT_PATH, CAPABILITY)), Gio.DBusCallFlags.NONE, -1, None)
    manager.call_sync("RequestDefaultAgent", GLib.Variant("(o)", (AGENT_PATH,)), Gio.DBusCallFlags.NONE, -1, None)


node = Gio.DBusNodeInfo.new_for_xml(INTROSPECTION)
assert node.interfaces[0].name == AGENT_INTERFACE, f"the agent serves {node.interfaces[0].name}"
registration = bus.register_object(AGENT_PATH, node.interfaces[0], on_call, None, None)
# bluetoothd not running (no adapter): exit non-zero, the shell retries later
register()
emit({"type": "ready"})

stdin = Gio.DataInputStream.new(UnixInputStream.new(sys.stdin.fileno(), False))
stdin.read_line_async(GLib.PRIORITY_DEFAULT, None, on_stdin)
loop = GLib.MainLoop()
# bluetoothd gone (restart, crash): its agent registration went with it, so quit and let the shell's retry register anew
Gio.bus_watch_name_on_connection(bus, BLUEZ, Gio.BusNameWatcherFlags.NONE, None, lambda *_: loop.quit())
loop.run()
