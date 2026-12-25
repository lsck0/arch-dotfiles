#!/usr/bin/env python3
"""Color grading in the display hardware: one owner for every output's KMS CTM and gamma LUT.

A full-screen compositor shader keeps the gpu rendering every frame, blocks direct scanout and adds
latency. The display engine applies the 3x3 color transform matrix (CTM) and then the per-channel
gamma LUT to every scanned-out pixel for free, so the daemon uploads both once per output and
sleeps in select until an output, or a setting, changes.

Presets (PRESETS below, the single list; toggles and the bar read it through `list` / `status`):
    off            identity everywhere
    warm-contrast  contrast 1.10 around mid grey, black point 0.010, gamma 1.07, 6000K (the default)
    reading        4500K, contrast 0.92, blacks lifted to 4%: paper-like, low strain
    grayscale      every channel gets Rec.709 luma, then the warm-contrast curve
Night light (its warmth, 4000K unless set) and brightness compose with any preset:
CTM = brightness * whitepoint * preset. The whitepoint is the warmer of the preset's and the night
light's, never both multiplied.

State: the preset, night light and its warmth persist ($XDG_STATE_HOME/color-grading/), so a login
keeps them; toggle-nightlight.nu's schedule switches night light at its times. Brightness is volatile
($XDG_RUNTIME_DIR/color-grading/) so a reboot starts at full brightness. The files are the source of
truth; `set` writes them and reloads the service, the daemon rereads them on SIGHUP (systemd
ExecReload), so nothing polls and a stopped daemon loses nothing.

Example:
    color-grading.py run                     # the daemon, what color-grading.service runs
    color-grading.py list                    # preset names in cycle order
    color-grading.py set preset reading      # also: set nightlight on, set kelvin 3500, set brightness -5
    color-grading.py status                  # json for the bar: settings plus the preset table

Hyprland resets CTM and LUT when the client disconnects, so stopping or crashing the daemon is a
clean off switch. Hyprland lets only the first CTM client own it: hyprsunset must not run.

Rejected alternatives:
    - saturation boost and vibrance: saturation > 1 needs negative off-diagonal CTM entries, which
      hyprland-ctm-control-v1 rejects (CTMControl.cpp: el < 0 is invalid_matrix), vibrance is not
      linear at all, the monitors' DDC/CI has no saturation VCP (0x8A), and Hyprland exposes no KMS
      3D LUT. The vivid screen shader (toggle-shader.nu) is the opt-in for that.
    - hyprsunset: temperature and a brightness scalar only, no arbitrary matrix for grayscale.
    - wl-gammactl, gammastep, wlsunset, wl-gammarelay-rs: temperature, brightness or a bare gamma
      exponent, none takes contrast around mid grey with a black point.
    - pywayland: not packaged in the arch repos and needs a scanner step for wlr protocols; the
      handful of messages used here are cheaper written against the wire format directly.
    - a control socket: the state files are needed for persistence anyway, a second channel that
      can disagree with them would be two sources of truth.
"""

from __future__ import annotations

import argparse
import dataclasses
import fcntl
import itertools
import json
import math
import os
import selectors
import signal
import socket
import struct
import subprocess
import sys
import tempfile

Matrix = tuple[float, float, float, float, float, float, float, float, float]


@dataclasses.dataclass(frozen=True)
class Curve:
    """Per-channel tone curve: contrast around mid grey, black point, gamma, then the output range."""

    contrast: float
    blackpoint: float
    gamma: float
    floor: float
    ceiling: float


@dataclasses.dataclass(frozen=True)
class Preset:
    name: str
    label: str
    curve: Curve
    matrix: Matrix
    kelvin: int | None


@dataclasses.dataclass(frozen=True)
class Settings:
    preset: Preset
    nightlight: bool
    night_kelvin: int
    brightness_percent: int


@dataclasses.dataclass
class Output:
    global_name: int
    output_id: int
    version: int
    control_id: int | None = None
    gamma_size: int | None = None
    name: str = "?"


@dataclasses.dataclass
class Client:
    sock: socket.socket
    registry_id: int
    sync_id: int
    id_next: int
    settings: Settings
    synced: bool = False
    gamma_manager_id: int | None = None
    ctm_manager_id: int | None = None
    ctm_blocked: bool = False
    outputs: dict[int, Output] = dataclasses.field(default_factory=dict)
    objects: dict[int, Output] = dataclasses.field(default_factory=dict)
    outputs_pending: list[tuple[int, int]] = dataclasses.field(default_factory=list)
    inbox: bytearray = dataclasses.field(default_factory=bytearray)


class ProtocolError(Exception):
    """The compositor sent something this client cannot continue from."""


MID_GREY = 0.5
IDENTITY: Matrix = (1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0)
LUMA = (0.2126, 0.7152, 0.0722)
CURVE_IDENTITY = Curve(contrast=1.0, blackpoint=0.0, gamma=1.0, floor=0.0, ceiling=1.0)
CURVE_CONTRAST = Curve(contrast=1.10, blackpoint=0.010, gamma=1.07, floor=0.0, ceiling=1.0)

PRESETS: dict[str, Preset] = {
    p.name: p
    for p in (
        Preset("off", "Off", CURVE_IDENTITY, IDENTITY, None),
        Preset("warm-contrast", "Warm contrast", CURVE_CONTRAST, IDENTITY, 6000),
        Preset(
            "reading",
            "Reading",
            Curve(contrast=0.92, blackpoint=0.0, gamma=1.0, floor=0.04, ceiling=1.0),
            IDENTITY,
            4500,
        ),
        Preset("grayscale", "Grayscale", CURVE_CONTRAST, LUMA * 3, None),
    )
}
PRESET_DEFAULT = PRESETS["warm-contrast"]
assert all(math.isfinite(v) for p in PRESETS.values() for v in p.matrix), "a preset's matrix has an infinite entry"
assert all(v >= 0 for p in PRESETS.values() for v in p.matrix), "hyprland-ctm-control-v1 rejects a negative entry"
assert all(0 <= p.curve.floor < p.curve.ceiling <= 1 for p in PRESETS.values()), "a preset's output range is empty"
assert all(p.curve.contrast > 0 for p in PRESETS.values()), "a preset's contrast inverts the picture"
assert all(0 <= p.curve.blackpoint < 1 for p in PRESETS.values()), "a preset's black point swallows every level"
assert PRESETS["off"].matrix == IDENTITY, "off changes colors"

KELVIN_MIN, KELVIN_MAX = 1000, 20000
assert all(p.kelvin is None or KELVIN_MIN <= p.kelvin <= KELVIN_MAX for p in PRESETS.values()), "a preset past the fit"
# night light's warmth: the slider's range, warm enough to matter and never below the blackbody fit's red-only end
NIGHT_KELVIN_DEFAULT = 4000
NIGHT_KELVIN_MIN, NIGHT_KELVIN_MAX = 2500, 5500
assert KELVIN_MIN <= NIGHT_KELVIN_MIN <= NIGHT_KELVIN_DEFAULT <= NIGHT_KELVIN_MAX <= KELVIN_MAX
BRIGHTNESS_PERCENT_MIN = 10
BRIGHTNESS_PERCENT_DEFAULT = 100
BRIGHTNESS_PERCENT_MAX = 150
assert 0 < BRIGHTNESS_PERCENT_MIN <= BRIGHTNESS_PERCENT_DEFAULT <= BRIGHTNESS_PERCENT_MAX

STATE_DIR = os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"), "color-grading")
RUNTIME_DIR = os.path.join(os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}", "color-grading")
PRESET_PATH = os.path.join(STATE_DIR, "preset")
NIGHTLIGHT_PATH = os.path.join(STATE_DIR, "nightlight")
KELVIN_PATH = os.path.join(STATE_DIR, "kelvin")
BRIGHTNESS_PATH = os.path.join(RUNTIME_DIR, "brightness")
# the night light schedule desktop/color-grading's link writes, shown by status: off, sun or HH:MM-HH:MM
SCHEDULE_PATH = os.path.join(STATE_DIR, "schedule")
# each setting's state file, keyed by the command line's name
SETTING_PATHS = {
    "preset": PRESET_PATH,
    "nightlight": NIGHTLIGHT_PATH,
    "kelvin": KELVIN_PATH,
    "brightness": BRIGHTNESS_PATH,
}
assert len(set(SETTING_PATHS.values())) == len(SETTING_PATHS), "two settings share a state file"
# held across a set's read and write: a held key runs several at once, and one that read an older level lost the others
SET_LOCK_PATH = os.path.join(RUNTIME_DIR, "set.lock")
UNIT = "color-grading.service"

RAMP_VALUE_MAX = 0xFFFF
GAMMA_SIZE_MAX = 1 << 16
FIXED_ONE = 256
WIRE_FIXED_MAX = 0x7FFFFFFF // FIXED_ONE

WL_DISPLAY_ID = 1
CLIENT_ID_MAX = 0xFEFFFFFF
HEADER_SIZE_BYTES = 8
RECV_SIZE_BYTES = 4096

WL_DISPLAY_SYNC = 0
WL_DISPLAY_GET_REGISTRY = 1
WL_DISPLAY_EVENT_ERROR = 0
WL_DISPLAY_EVENT_DELETE_ID = 1
WL_REGISTRY_BIND = 0
WL_REGISTRY_EVENT_GLOBAL = 0
WL_REGISTRY_EVENT_GLOBAL_REMOVE = 1
WL_CALLBACK_EVENT_DONE = 0
WL_OUTPUT_RELEASE = 0
WL_OUTPUT_EVENT_NAME = 4
WL_OUTPUT_VERSION_RELEASE = 3
WL_OUTPUT_VERSION_NAME = 4
GAMMA_MANAGER_GET_GAMMA_CONTROL = 0
GAMMA_CONTROL_SET_GAMMA = 0
GAMMA_CONTROL_DESTROY = 1
GAMMA_CONTROL_EVENT_GAMMA_SIZE = 0
GAMMA_CONTROL_EVENT_FAILED = 1
CTM_MANAGER_SET_CTM_FOR_OUTPUT = 0
CTM_MANAGER_COMMIT = 1
CTM_MANAGER_EVENT_BLOCKED = 0
CTM_MANAGER_VERSION = 2

WL_OUTPUT = "wl_output"
GAMMA_MANAGER = "zwlr_gamma_control_manager_v1"
CTM_MANAGER = "hyprland_ctm_control_manager_v1"


def log(message: str) -> None:
    print(f"color-grading: {message}", file=sys.stderr, flush=True)


def wire_uint(value: int) -> bytes:
    assert 0 <= value <= 0xFFFFFFFF
    return struct.pack("=I", value)


def wire_fixed(value: float) -> bytes:
    assert math.isfinite(value), f"no fixed form for {value}"
    assert 0 <= value <= WIRE_FIXED_MAX, f"{value} overflows wl_fixed or is a CTM entry the protocol rejects"
    return struct.pack("=i", round(value * FIXED_ONE))


def wire_string(text: str) -> bytes:
    assert "\0" not in text, f"{text!r} ends early on the wire"
    data = text.encode() + b"\0"
    encoded = wire_uint(len(data)) + data + b"\0" * (-len(data) % 4)
    assert len(encoded) % 4 == 0, f"{text!r} leaves the next argument unaligned"
    return encoded


def wire_string_decode(payload: bytes, offset: int) -> tuple[str, int]:
    assert offset % 4 == 0, f"a wire argument never starts at {offset}"
    if offset + 4 > len(payload):
        raise ProtocolError("string length past end of message")

    (length,) = struct.unpack_from("=I", payload, offset)
    start, end = offset + 4, offset + 4 + length

    if length == 0 or end > len(payload) or payload[end - 1] != 0:
        raise ProtocolError("malformed string")

    return payload[start : end - 1].decode(errors="replace"), start + length + (-length % 4)


def file_read(path: str) -> str | None:
    try:
        with open(path) as fh:
            return fh.read().strip()
    except FileNotFoundError:
        return None


def file_write(path: str, text: str) -> None:
    assert path in SETTING_PATHS.values(), f"{path} is no setting's state file"
    assert "\n" not in text, f"{path} holds one line, got {text!r}"
    dirname = os.path.dirname(path)
    os.makedirs(dirname, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=dirname)

    try:
        with os.fdopen(fd, "w") as fh:
            fh.write(text + "\n")
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise


def matrix_multiply(a: Matrix, b: Matrix) -> Matrix:
    assert len(a) == len(b) == 9, f"a 3x3 matrix times one of {len(a)} and {len(b)} entries"
    product = tuple(sum(a[row * 3 + k] * b[k * 3 + col] for k in range(3)) for row in range(3) for col in range(3))
    assert len(product) == 9
    return product  # type: ignore[return-value]


def matrix_scale(s: float) -> Matrix:
    assert s > 0, f"a scale of {s} is a black screen"
    return (s, 0.0, 0.0, 0.0, s, 0.0, 0.0, 0.0, s)


def client_id_allocate(client: Client) -> int:
    object_id = client.id_next
    assert object_id < CLIENT_ID_MAX
    assert object_id not in client.objects, f"object {object_id} is still in use"
    client.id_next += 1
    return object_id


def client_request(client: Client, object_id: int, opcode: int, payload: bytes = b"", fd: int | None = None) -> None:
    size = HEADER_SIZE_BYTES + len(payload)
    assert size % 4 == 0, f"a request of {size} bytes desyncs the stream"
    assert size <= 0xFFFF, f"a request of {size} bytes overflows its size field"
    assert 0 <= opcode <= 0xFFFF, f"opcode {opcode} runs into the size field"
    assert object_id != 0, "a request to the null object"
    message = wire_uint(object_id) + wire_uint(size << 16 | opcode) + payload

    if fd is None:
        client.sock.sendall(message)
    else:
        sent = socket.send_fds(client.sock, [message], [fd])
        assert sent == len(message)


def client_bind(client: Client, global_name: int, interface: str, version: int) -> int:
    assert interface in (WL_OUTPUT, GAMMA_MANAGER, CTM_MANAGER), f"no events handled for {interface}"
    assert version >= 1, f"{interface} bound at version {version}"
    object_id = client_id_allocate(client)
    payload = wire_uint(global_name) + wire_string(interface) + wire_uint(version) + wire_uint(object_id)
    client_request(client, client.registry_id, WL_REGISTRY_BIND, payload)
    return object_id


def curve_apply(x: float, curve: Curve) -> float:
    """Contrast around mid grey, black point, gamma, then squeeze into [floor, ceiling]."""
    assert 0.0 <= x <= 1.0

    y = (x - MID_GREY) * curve.contrast + MID_GREY
    y = max(y - curve.blackpoint, 0.0) / (1.0 - curve.blackpoint)
    y = min(y, 1.0) ** curve.gamma
    y = curve.floor + (curve.ceiling - curve.floor) * y
    assert 0.0 <= y <= 1.0
    return y


def ramp_create(size: int, curve: Curve) -> bytes:
    """Red, green and blue ramps back to back as native-endian uint16, the layout set_gamma expects."""
    assert 2 <= size <= GAMMA_SIZE_MAX
    ramp = [round(curve_apply(i / (size - 1), curve) * RAMP_VALUE_MAX) for i in range(size)]
    assert all(a <= b for a, b in itertools.pairwise(ramp)), "a ramp that falls inverts a band of levels"
    assert ramp[0] < ramp[-1], f"a flat ramp at {ramp[0]} shows one grey"
    table = struct.pack(f"={size}H", *ramp) * 3
    assert len(table) == size * 3 * 2
    return table


def matrix_for_kelvin(kelvin: int) -> Matrix:
    """Tanner Helland's blackbody fit exactly as hyprsunset computes it, integer hundreds included."""
    assert KELVIN_MIN <= kelvin <= KELVIN_MAX
    t = kelvin // 100

    if t <= 66:
        r = 255.0
        g = min(max(99.4708025861 * math.log(t) - 161.1195681661, 0.0), 255.0)
        b = 0.0 if t <= 19 else min(max(math.log(t - 10) * 138.5177312231 - 305.0447927307, 0.0), 255.0)
    else:
        r = min(max(329.698727446 * (t - 60) ** -0.1332047592, 0.0), 255.0)
        g = min(max(288.1221695283 * (t - 60) ** -0.0755148492, 0.0), 255.0)
        b = 255.0

    assert max(r, g, b) == 255.0, f"{kelvin}K dims every channel: {r}, {g}, {b}"
    return (r / 255, 0.0, 0.0, 0.0, g / 255, 0.0, 0.0, 0.0, b / 255)


def ctm_compose(settings: Settings) -> Matrix:
    assert BRIGHTNESS_PERCENT_MIN <= settings.brightness_percent <= BRIGHTNESS_PERCENT_MAX, settings.brightness_percent
    night_kelvin = settings.night_kelvin if settings.nightlight else None
    kelvins = [k for k in (settings.preset.kelvin, night_kelvin) if k is not None]
    whitepoint = matrix_for_kelvin(min(kelvins)) if kelvins else IDENTITY

    ctm = matrix_multiply(
        matrix_scale(settings.brightness_percent / 100), matrix_multiply(whitepoint, settings.preset.matrix)
    )

    assert all(math.isfinite(v) for v in ctm), ctm
    assert all(v >= 0 for v in ctm), ctm
    return ctm


def preset_parse(text: str) -> Preset:
    if text not in PRESETS:
        raise ValueError(f"unknown preset {text!r}, expected one of {', '.join(PRESETS)}")
    return PRESETS[text]


def nightlight_parse(text: str) -> bool:
    if text not in ("on", "off"):
        raise ValueError(f"nightlight must be on or off, got {text!r}")
    return text == "on"


def kelvin_parse(text: str) -> int:
    if not text.isdigit() or not NIGHT_KELVIN_MIN <= int(text) <= NIGHT_KELVIN_MAX:
        raise ValueError(f"kelvin must be {NIGHT_KELVIN_MIN} to {NIGHT_KELVIN_MAX}, got {text!r}")
    return int(text)


def brightness_parse(text: str, current_percent: int) -> int:
    """Absolute percent, or a +N / -N step from the current value, clamped to a visible range."""
    if not text.lstrip("+-").isdigit():
        raise ValueError(f"brightness must be N, +N or -N percent, got {text!r}")
    value = current_percent + int(text) if text[0] in "+-" else int(text)
    return min(max(value, BRIGHTNESS_PERCENT_MIN), BRIGHTNESS_PERCENT_MAX)


def settings_load() -> Settings:
    """Missing files are defaults; a corrupt one is logged and replaced by its default, never fatal."""
    values = {}

    for key, path, parse, default in (
        ("preset", PRESET_PATH, preset_parse, PRESET_DEFAULT),
        ("nightlight", NIGHTLIGHT_PATH, nightlight_parse, False),
        ("night_kelvin", KELVIN_PATH, kelvin_parse, NIGHT_KELVIN_DEFAULT),
        ("brightness_percent", BRIGHTNESS_PATH, lambda t: brightness_parse(t, 0), BRIGHTNESS_PERCENT_DEFAULT),
    ):
        text = file_read(path)

        try:
            values[key] = default if text is None else parse(text)
        except ValueError as error:
            log(f"{path}: {error}, using the default")
            values[key] = default

    return Settings(**values)


def settings_texts(settings: Settings) -> dict[str, str]:
    """Each setting as its state file and `get` hold it, keyed like SETTING_PATHS."""
    texts = {
        "preset": settings.preset.name,
        "nightlight": "on" if settings.nightlight else "off",
        "kelvin": str(settings.night_kelvin),
        "brightness": str(settings.brightness_percent),
    }
    assert texts.keys() == SETTING_PATHS.keys(), f"a setting without its file: {texts.keys() ^ SETTING_PATHS.keys()}"
    assert PRESETS.get(texts["preset"]) is settings.preset, f"{texts['preset']} reads back as another preset"
    return texts


def output_attach(client: Client, global_name: int, version: int) -> None:
    assert client.synced, f"output {global_name} bound before the managers are known"
    assert global_name not in client.outputs, f"output {global_name} bound twice"

    bound = min(version, WL_OUTPUT_VERSION_NAME)
    output = Output(
        global_name=global_name, output_id=client_bind(client, global_name, WL_OUTPUT, bound), version=bound
    )

    client.outputs[global_name] = output
    client.objects[output.output_id] = output

    if client.gamma_manager_id is not None:
        output.control_id = client_id_allocate(client)
        client_request(
            client,
            client.gamma_manager_id,
            GAMMA_MANAGER_GET_GAMMA_CONTROL,
            wire_uint(output.control_id) + wire_uint(output.output_id),
        )
        client.objects[output.control_id] = output


def output_control_destroy(client: Client, output: Output) -> None:
    if output.control_id is None:
        return
    assert client.objects.get(output.control_id) is output, (
        f"{output.name}: its gamma control belongs to another output"
    )
    client_request(client, output.control_id, GAMMA_CONTROL_DESTROY)
    client.objects.pop(output.control_id, None)
    output.control_id = None
    output.gamma_size = None


def output_detach(client: Client, global_name: int) -> None:
    output = client.outputs.pop(global_name)
    output_control_destroy(client, output)
    client.objects.pop(output.output_id, None)
    assert all(kept is not output for kept in client.objects.values()), f"{output.name}: gone, yet still gets events"

    if output.version >= WL_OUTPUT_VERSION_RELEASE:
        client_request(client, output.output_id, WL_OUTPUT_RELEASE)

    log(f"{output.name}: gone")


def output_lut_upload(client: Client, output: Output) -> None:
    """Hand the ramp over in a memfd; Hyprland read()s it from the shared file offset, hence the rewind."""
    assert output.control_id is not None, f"{output.name}: no gamma control to upload to"
    assert output.gamma_size is not None, f"{output.name}: its LUT size is not known yet"

    fd = os.memfd_create("color-grading", os.MFD_CLOEXEC)

    try:
        table = ramp_create(output.gamma_size, client.settings.preset.curve)
        written = os.write(fd, table)
        assert written == len(table), f"{output.name}: {written} of {len(table)} ramp bytes in the memfd"
        os.lseek(fd, 0, os.SEEK_SET)
        client_request(client, output.control_id, GAMMA_CONTROL_SET_GAMMA, fd=fd)
    finally:
        os.close(fd)


def ctm_commit(client: Client) -> None:
    """Every output in one commit: the protocol resets any output left out to identity."""
    if client.ctm_manager_id is None or client.ctm_blocked:
        return

    ctm = ctm_compose(client.settings)

    for output in client.outputs.values():
        payload = wire_uint(output.output_id) + b"".join(wire_fixed(v) for v in ctm)
        client_request(client, client.ctm_manager_id, CTM_MANAGER_SET_CTM_FOR_OUTPUT, payload)

    client_request(client, client.ctm_manager_id, CTM_MANAGER_COMMIT)


def client_apply(client: Client) -> None:
    for output in client.outputs.values():
        if output.gamma_size is not None:
            output_lut_upload(client, output)

    ctm_commit(client)
    texts = settings_texts(client.settings)
    nightlight = f"nightlight {texts['nightlight']} at {texts['kelvin']}K"
    log(f"preset {texts['preset']}, {nightlight}, brightness {texts['brightness']}%")


def client_synced(client: Client) -> None:
    """The initial registry burst is complete: every global the compositor had is known."""
    assert not client.synced, "a second end of the registry burst"
    assert not client.outputs, "an output bound before the managers were known"
    client.synced = True

    if client.gamma_manager_id is None:
        log(f"compositor does not offer {GAMMA_MANAGER}, no tone curve")
    if client.ctm_manager_id is None:
        log(f"compositor does not offer {CTM_MANAGER}, no matrix, whitepoint or brightness")

    for global_name, version in client.outputs_pending:
        output_attach(client, global_name, version)
    client.outputs_pending.clear()

    ctm_commit(client)


def event_dispatch(client: Client, object_id: int, opcode: int, payload: bytes) -> None:
    if object_id == WL_DISPLAY_ID:
        if opcode == WL_DISPLAY_EVENT_ERROR:
            (failed_id, code), (message, _) = struct.unpack_from("=II", payload), wire_string_decode(payload, 8)
            raise ProtocolError(f"compositor error on object {failed_id}, code {code}: {message}")
        if opcode != WL_DISPLAY_EVENT_DELETE_ID:
            raise ProtocolError(f"unknown wl_display event {opcode}")
    elif object_id == client.registry_id:
        if opcode == WL_REGISTRY_EVENT_GLOBAL:
            (global_name,) = struct.unpack_from("=I", payload)
            interface, offset = wire_string_decode(payload, 4)
            (version,) = struct.unpack_from("=I", payload, offset)

            if interface == GAMMA_MANAGER and client.gamma_manager_id is None:
                client.gamma_manager_id = client_bind(client, global_name, GAMMA_MANAGER, 1)
            elif interface == CTM_MANAGER and client.ctm_manager_id is None:
                client.ctm_manager_id = client_bind(client, global_name, CTM_MANAGER, min(version, CTM_MANAGER_VERSION))
            elif interface == WL_OUTPUT and client.synced:
                output_attach(client, global_name, version)
                ctm_commit(client)
            elif interface == WL_OUTPUT:
                client.outputs_pending.append((global_name, version))
        elif opcode == WL_REGISTRY_EVENT_GLOBAL_REMOVE:
            (global_name,) = struct.unpack_from("=I", payload)
            if global_name in client.outputs:
                output_detach(client, global_name)
        else:
            raise ProtocolError(f"unknown wl_registry event {opcode}")
    elif object_id == client.sync_id:
        if opcode != WL_CALLBACK_EVENT_DONE:
            raise ProtocolError(f"unknown wl_callback event {opcode}")
        client_synced(client)
    elif object_id == client.ctm_manager_id:
        if opcode != CTM_MANAGER_EVENT_BLOCKED:
            raise ProtocolError(f"unknown {CTM_MANAGER} event {opcode}")
        client.ctm_blocked = True
        log("another client owns the CTM (hyprsunset still running?), no matrix, whitepoint or brightness")
    elif object_id in client.objects:
        output = client.objects[object_id]
        if object_id == output.output_id:
            if opcode == WL_OUTPUT_EVENT_NAME:
                output.name, _ = wire_string_decode(payload, 0)
        elif object_id != output.control_id:
            pass  # events still in flight for a control already destroyed
        elif opcode == GAMMA_CONTROL_EVENT_GAMMA_SIZE:
            (size,) = struct.unpack_from("=I", payload)
            if not 2 <= size <= GAMMA_SIZE_MAX:
                log(f"{output.name}: gamma size {size} out of range, no tone curve")
                output_control_destroy(client, output)
                return
            output.gamma_size = size
            output_lut_upload(client, output)
            log(f"{output.name}: graded ({size} entries)")
        elif opcode == GAMMA_CONTROL_EVENT_FAILED:
            log(f"{output.name}: gamma control refused")
            output_control_destroy(client, output)
        else:
            raise ProtocolError(f"unknown zwlr_gamma_control_v1 event {opcode}")
    elif object_id >= client.id_next:
        raise ProtocolError(f"event for object {object_id} that was never created")


def client_connect(settings: Settings) -> Client:
    display = os.environ.get("WAYLAND_DISPLAY")
    if not display:
        raise ProtocolError("WAYLAND_DISPLAY is unset, not inside a wayland session")

    path = display if display.startswith("/") else os.path.join(os.environ.get("XDG_RUNTIME_DIR", ""), display)
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM | socket.SOCK_CLOEXEC)

    try:
        sock.connect(path)
    except OSError as error:
        sock.close()
        raise ProtocolError(f"cannot connect to {path}: {error.strerror}") from error

    client = Client(
        sock=sock,
        registry_id=WL_DISPLAY_ID + 1,
        sync_id=WL_DISPLAY_ID + 2,
        id_next=WL_DISPLAY_ID + 3,
        settings=settings,
    )

    client_request(client, WL_DISPLAY_ID, WL_DISPLAY_GET_REGISTRY, wire_uint(client.registry_id))
    client_request(client, WL_DISPLAY_ID, WL_DISPLAY_SYNC, wire_uint(client.sync_id))

    return client


def client_receive(client: Client) -> None:
    data = client.sock.recv(RECV_SIZE_BYTES)
    if not data:
        raise ProtocolError("compositor closed the connection")
    client.inbox += data

    while len(client.inbox) >= HEADER_SIZE_BYTES:
        object_id, word = struct.unpack_from("=II", client.inbox)
        size, opcode = word >> 16, word & 0xFFFF

        if size < HEADER_SIZE_BYTES or size % 4:
            raise ProtocolError(f"malformed message size {size}")
        if len(client.inbox) < size:
            break

        payload = bytes(client.inbox[HEADER_SIZE_BYTES:size])
        del client.inbox[:size]
        event_dispatch(client, object_id, opcode, payload)

    assert len(client.inbox) < 0xFFFF, f"{len(client.inbox)} bytes kept, more than one whole message"


def daemon_run(client: Client, wake: socket.socket) -> None:
    """Blocks in select: wayland events, or a SIGHUP byte on the wakeup socket meaning the state files changed."""
    selector = selectors.DefaultSelector()
    selector.register(client.sock, selectors.EVENT_READ)
    selector.register(wake, selectors.EVENT_READ)

    while True:
        for key, _ in selector.select():
            if key.fileobj is wake:
                wake.recv(RECV_SIZE_BYTES)
                client.settings = settings_load()
                client_apply(client)
            else:
                client_receive(client)


def command_run() -> int:
    wake, wake_write = socket.socketpair()
    wake_write.setblocking(False)
    signal.set_wakeup_fd(wake_write.fileno())
    signal.signal(signal.SIGHUP, lambda *_: None)

    try:
        client = client_connect(settings_load())
        log(f"preset {client.settings.preset.name}")
        daemon_run(client, wake)
    except ProtocolError as error:
        log(str(error))
        return 1
    except KeyboardInterrupt:
        return 0

    raise AssertionError("daemon_run only returns by raising")


def command_set(key: str, value: str) -> int:
    os.makedirs(RUNTIME_DIR, exist_ok=True)
    with open(SET_LOCK_PATH, "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        settings = settings_load()

        try:
            if key == "preset":
                settings = dataclasses.replace(settings, preset=preset_parse(value))
            elif key == "nightlight":
                settings = dataclasses.replace(settings, nightlight=nightlight_parse(value))
            elif key == "kelvin":
                settings = dataclasses.replace(settings, night_kelvin=kelvin_parse(value))
            else:
                assert key == "brightness"
                settings = dataclasses.replace(
                    settings, brightness_percent=brightness_parse(value, settings.brightness_percent)
                )
        except ValueError as error:
            log(str(error))
            return 2

        # only the key set: rewriting the others from this snapshot would undo a concurrent set of theirs
        file_write(SETTING_PATHS[key], settings_texts(settings)[key])

    subprocess.run(["systemctl", "--user", "--quiet", "try-reload-or-restart", UNIT], check=False)
    return 0


def command_status() -> int:
    settings = settings_load()
    print(
        json.dumps(
            {
                "preset": settings.preset.name,
                "default": PRESET_DEFAULT.name,
                "nightlight": settings.nightlight,
                "kelvin": settings.night_kelvin,
                "kelvinMin": NIGHT_KELVIN_MIN,
                "kelvinMax": NIGHT_KELVIN_MAX,
                "schedule": file_read(SCHEDULE_PATH) or "off",
                "brightness": settings.brightness_percent,
                "presets": [{"name": p.name, "label": p.label} for p in PRESETS.values()],
            }
        )
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Color grading in the display CTM and gamma LUT.")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("run", help="the daemon: own CTM and gamma LUT of every output, reload on SIGHUP")
    commands.add_parser("list", help="preset names in cycle order")
    commands.add_parser("status", help="settings and the preset table as json")
    get = commands.add_parser("get", help="print one setting")
    get.add_argument("key", choices=tuple(SETTING_PATHS))
    set_ = commands.add_parser("set", help="change one setting and reload the daemon")
    set_.add_argument("key", choices=tuple(SETTING_PATHS))
    set_.add_argument("value", help="preset name, on|off, kelvin K, or brightness N|+N|-N percent")
    args = parser.parse_args()

    if args.command == "run":
        return command_run()
    if args.command == "list":
        print("\n".join(PRESETS))
        return 0
    if args.command == "status":
        return command_status()
    if args.command == "get":
        print(settings_texts(settings_load())[args.key])
        return 0

    assert args.command == "set"
    return command_set(args.key, args.value)


if __name__ == "__main__":
    sys.exit(main())
