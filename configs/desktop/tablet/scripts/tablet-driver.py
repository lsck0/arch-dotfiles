#!/usr/bin/env python3
"""Userspace driver for the SZ PENG YI [T1161] tablet (08f2:6811).

Sends the unlock handshake, reads the pen and buttons over hidraw, rescales X onto its full range and republishes
them as uinput devices. Runs as root (hidraw, /dev/uinput) and exits when the tablet is unplugged; udev starts it
again. README.md says why no kernel driver does this.
"""

from __future__ import annotations

import argparse
import ctypes
import errno
import fcntl
import glob
import json
import os
import select
import struct
import sys
import time

VENDOR = 0x08F2
PRODUCT = 0x6811
BUS_USB = 0x03
HID_ID = f"{BUS_USB:04X}:{VENDOR:08X}:{PRODUCT:08X}"
DEVICE_NAME = "SDD Tablet T1161"
DEVICE_VERSION = 2

PEN_INTERFACE = "01"
BUTTON_INTERFACE = "02"
HIDRAW_READ_BYTES = 64
HIDRAW_POLL_S = 0.25
UNLOCK_SETTLE_S = 0.3

PEN_REPORT_ID = 9
PEN_REPORT_LEN = 10

SLEEP_PEN_REPORT_ID = 5

BUTTON_REPORT_ID = 1
BUTTON_REPORT_LEN = 8

PEN_BUTTON_BITS = {
    (5, 0x20): "BTN_STYLUS",  # lower
    (5, 0x10): "BTN_STYLUS2",  # upper
}

EXPRESS_KEY_BITS = [(4, 1 << bit) for bit in range(8)] + [(5, 1 << bit) for bit in range(4)]
EXPRESS_KEY_NAMES = [f"KEY_F{n}" for n in range(13, 25)]

TIP_BIT = 0x01
ERASER_BIT = 0x04
IN_RANGE_BIT = 0x40

PROXIMITY_TIMEOUT_S = 0.2

WRONG_MODE_LIMIT = 100
MAX_RETOGGLES = 6

RAW_MAX = 32767
PRESSURE_MAX = 16383

TIP_FLOOR = 1638  # 10% of PRESSURE_MAX, above libinput's 5% tip threshold

AREA_W_MM = 205.0
AREA_H_MM = 137.0

OUT_MAX = 32767

DEFAULT_CALIB = {"x_min": (RAW_MAX + 1) // 2, "x_max": RAW_MAX, "y_min": 0, "y_max": RAW_MAX}
CALIB_PATH = "/var/lib/tablet-driver/calibration.json"
CALIB_SAMPLES_MIN = 200
CALIB_SPAN_MIN = 4096

UNLOCK_COMMANDS = [
    bytes([0x08, 0x03, 0xFC, 0x03, 0x87, 0x00, 0xFF, 0xF0]),
    bytes([0x08, 0x07, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF]),
    bytes([0x08, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]),
    bytes([0x08, 0x06, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]),
    bytes([0x08, 0x06, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00]),
    bytes([0x08, 0x01, 0xFC, 0x03, 0x87, 0x00, 0xFF, 0xF0]),
]
UNLOCK_GAP_S = 0.05  # back-to-back commands leave the device in sleep mode


def log(msg: str) -> None:
    print(msg, flush=True)


def find_hidraw(interface: str) -> str | None:
    """Return the hidraw node of our tablet on the given USB interface number."""
    assert len(interface) == 2 and interface.isdigit(), f"find_hidraw: sysfs never reads {interface!r}"
    for node in sorted(glob.glob("/dev/hidraw*")):
        sysfs = "/sys/class/hidraw/" + os.path.basename(node) + "/device"
        try:
            if HID_ID not in open(sysfs + "/uevent").read():
                continue
            usb_iface = os.path.dirname(os.path.realpath(sysfs))
            if open(usb_iface + "/bInterfaceNumber").read().strip() == interface:
                return node
        except OSError:
            continue
    return None


def wait_for_hidraw(interface: str, timeout: float) -> str | None:
    assert interface in (PEN_INTERFACE, BUTTON_INTERFACE), f"wait_for_hidraw: the tablet has no interface {interface}"
    deadline = time.time() + timeout
    while time.time() < deadline:
        node = find_hidraw(interface)
        if node:
            return node
        time.sleep(HIDRAW_POLL_S)
    return None


def hidiocsfeature(length: int) -> int:
    assert length > 0, "hidiocsfeature: a report holds its id at least"
    assert length < 1 << 14, f"hidiocsfeature: {length} runs into the direction bits"
    return (3 << 30) | (length << 16) | (ord("H") << 8) | 0x06


def unlock(node: str) -> bool:
    """Toggle the pen between report 9 and 6; run() re-sends it when the pen speaks the wrong report, see README.md."""
    lengths = {len(cmd) for cmd in UNLOCK_COMMANDS}
    assert len(lengths) == 1, f"unlock: the feature report has one length, not {lengths}"
    assert all(cmd[0] == 0x08 for cmd in UNLOCK_COMMANDS), "unlock: the tablet listens on feature report 8 only"
    try:
        fd = os.open(node, os.O_RDWR)
    except OSError as exc:
        log(f"unlock: cannot open {node}: {exc}")
        return False
    try:
        for cmd in UNLOCK_COMMANDS:
            buf = ctypes.create_string_buffer(cmd, len(cmd))
            try:
                fcntl.ioctl(fd, hidiocsfeature(len(cmd)), buf)
            except OSError as exc:
                log(f"unlock: command {cmd.hex(' ')} failed: {exc}")
                return False
            time.sleep(UNLOCK_GAP_S)
    finally:
        os.close(fd)
    log(f"unlock: handshake accepted on {node}")
    return True


def uinput_create(caps: dict, name: str, **extra):
    """A uinput device under the tablet's own ids, BUS_USB so udev classifies it like a real tablet."""
    from evdev import UInput

    assert caps, f"uinput_create: {name} could send nothing"
    assert name.startswith(DEVICE_NAME), f"uinput_create: no udev rule gives the seat {name}"
    assert len(name) < 80, f"uinput_create: uinput cuts {name} at 79 characters"

    ui = UInput(caps, name=name, vendor=VENDOR, product=PRODUCT, version=DEVICE_VERSION, bustype=BUS_USB, **extra)
    node = getattr(getattr(ui, "device", None), "path", None) or "pending"
    log(f"uinput: created {ui.name} at {node}")
    return ui


def make_uinput(calib: dict):
    from evdev import AbsInfo
    from evdev import ecodes as e

    res_x = round(OUT_MAX / AREA_W_MM)
    res_y = round(OUT_MAX / AREA_H_MM)
    # libinput takes the pad's size, and with it the aspect ratio, from range over resolution
    assert abs(OUT_MAX / res_x - AREA_W_MM) < 1, f"make_uinput: {res_x}/mm is no pad {AREA_W_MM} mm wide"
    assert abs(OUT_MAX / res_y - AREA_H_MM) < 1, f"make_uinput: {res_y}/mm is no pad {AREA_H_MM} mm high"
    assert calib.keys() == DEFAULT_CALIB.keys(), f"make_uinput: not a calibration: {calib}"

    caps = {
        e.EV_KEY: [
            e.BTN_TOOL_PEN,
            e.BTN_TOOL_RUBBER,
            e.BTN_TOUCH,
            e.BTN_STYLUS,
            e.BTN_STYLUS2,
        ],
        e.EV_ABS: [
            (e.ABS_X, AbsInfo(0, 0, OUT_MAX, 0, 0, res_x)),
            (e.ABS_Y, AbsInfo(0, 0, OUT_MAX, 0, 0, res_y)),
            (e.ABS_PRESSURE, AbsInfo(0, 0, PRESSURE_MAX, 0, 0, 0)),
            (e.ABS_TILT_X, AbsInfo(0, -127, 127, 0, 0, 0)),
            (e.ABS_TILT_Y, AbsInfo(0, -127, 127, 0, 0, 0)),
        ],
    }
    ui = uinput_create(caps, DEVICE_NAME, input_props=[e.INPUT_PROP_DIRECT])
    log("uinput: X raw {x_min}..{x_max} -> 0..{m}, Y raw {y_min}..{y_max} -> 0..{m}".format(m=OUT_MAX, **calib))
    return ui


def make_keys_uinput():
    """A keyboard apart from the tablet: extra keys on a USB tablet make libinput see a pad, see README.md."""
    from evdev import ecodes as e

    assert len(EXPRESS_KEY_NAMES) == len(EXPRESS_KEY_BITS), "make_keys_uinput: a pad key without a name"
    assert len(set(EXPRESS_KEY_NAMES)) == len(EXPRESS_KEY_NAMES), "make_keys_uinput: two pad keys send one code"
    return uinput_create({e.EV_KEY: [getattr(e, name) for name in EXPRESS_KEY_NAMES]}, f"{DEVICE_NAME} Keys")


def scale(value: int, lo: int, hi: int) -> int:
    if hi <= lo:
        return 0
    scaled = max(0, min(OUT_MAX, round((value - lo) * OUT_MAX / (hi - lo))))
    assert 0 <= scaled <= OUT_MAX, f"scale: {value} in {lo}..{hi} left the axis at {scaled}"
    assert lo < value or scaled == 0, f"scale: {value} under {lo} reached {scaled}"
    return scaled


def pressure_for(tip_down: bool, raw: int) -> int:
    """The tip switch decides contact: raw pressure reads 29 on hover and 11 on a light touch."""
    if not tip_down:
        return 0
    assert TIP_FLOOR > PRESSURE_MAX * 0.05, f"pressure_for: libinput reads a tip at {TIP_FLOOR} as hovering"
    raw = max(0, min(raw, PRESSURE_MAX))
    pressure = TIP_FLOOR + round(raw * (PRESSURE_MAX - TIP_FLOOR) / PRESSURE_MAX)
    assert TIP_FLOOR <= pressure <= PRESSURE_MAX, f"pressure_for: {raw} became {pressure}"
    return pressure


def load_calibration(path: str) -> dict:
    calib = dict(DEFAULT_CALIB)

    try:
        with open(path) as fh:
            stored = json.load(fh)
        for key in DEFAULT_CALIB:
            if isinstance(stored.get(key), int):
                calib[key] = stored[key]
        log(f"calibration: loaded {path} -> {calib}")
    except FileNotFoundError:
        log(f"calibration: {path} absent, using defaults {calib}")
    except (OSError, ValueError) as exc:
        log(f"calibration: ignoring unreadable {path}: {exc}")

    assert calib.keys() == DEFAULT_CALIB.keys(), f"load_calibration: {path} added or dropped an edge: {calib}"
    return calib


def save_calibration(path: str, calib: dict) -> None:
    assert calib.keys() == DEFAULT_CALIB.keys(), f"save_calibration: load_calibration skips some of {calib}"
    assert calib["x_min"] < calib["x_max"], f"save_calibration: every X would map to 0: {calib}"
    assert calib["y_min"] < calib["y_max"], f"save_calibration: every Y would map to 0: {calib}"
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w") as fh:
        json.dump(calib, fh, indent=2, sort_keys=True)
        fh.write("\n")
    os.replace(tmp, path)
    assert load_calibration(path) == calib, f"save_calibration: {path} reads back differently"
    log(f"calibration: wrote {path}")


def read_pen_reports(fd: int, duration: float):
    """Yield (status, x, y) of every full pen report for `duration` seconds."""
    assert PEN_REPORT_LEN <= HIDRAW_READ_BYTES, "read_pen_reports: one read cuts a report"
    assert PEN_REPORT_LEN == struct.calcsize("<BBHHHbb"), f"read_pen_reports: no pen report has {PEN_REPORT_LEN} bytes"
    deadline = time.time() + duration
    while time.time() < deadline:
        ready, _, _ = select.select([fd], [], [], 0.2)
        if not ready:
            continue
        try:
            data = os.read(fd, HIDRAW_READ_BYTES)
        except OSError as exc:
            if exc.errno in (errno.EAGAIN, errno.EINTR):
                continue
            raise
        if len(data) < PEN_REPORT_LEN or data[0] != PEN_REPORT_ID:
            continue
        yield (data[1], *struct.unpack_from("<HH", data, 2))


def calibrate(node: str, duration: float, path: str) -> int:
    log(f"calibration: sweep the whole pad for {duration:.0f}s, edges included")
    fd = os.open(node, os.O_RDONLY | os.O_NONBLOCK)

    xs: list[int] = []
    ys: list[int] = []
    try:
        for status, x, y in read_pen_reports(fd, duration):
            if not status & IN_RANGE_BIT:
                continue
            xs.append(x)
            ys.append(y)
    finally:
        os.close(fd)

    assert len(xs) == len(ys), f"calibrate: {len(xs)} X for {len(ys)} Y"
    if len(xs) < CALIB_SAMPLES_MIN:
        log(f"calibration: only {len(xs)} samples, refusing to guess")
        return 1

    calib = {"x_min": min(xs), "x_max": max(xs), "y_min": min(ys), "y_max": max(ys)}
    span_x = calib["x_max"] - calib["x_min"]
    span_y = calib["y_max"] - calib["y_min"]

    log(
        f"calibration: {len(xs)} samples, X {calib['x_min']}..{calib['x_max']} "
        f"(span {span_x}), Y {calib['y_min']}..{calib['y_max']} (span {span_y})"
    )

    if span_x < CALIB_SPAN_MIN or span_y < CALIB_SPAN_MIN:
        log("calibration: span too small, the pad was not swept fully")
        return 1

    save_calibration(path, calib)
    return 0


def run(node: str, calib: dict) -> int:
    from evdev import ecodes as e

    button_bits = [*PEN_BUTTON_BITS, *EXPRESS_KEY_BITS]
    assert len(set(button_bits)) == len(button_bits), "run: one bit of the button report means two buttons"
    assert max(offset for offset, _ in button_bits) < BUTTON_REPORT_LEN, "run: a button behind the end of its report"
    assert BUTTON_REPORT_ID != SLEEP_PEN_REPORT_ID, "run: a sleeping pen would press buttons"
    assert PROXIMITY_TIMEOUT_S > 0, "run: a pen in range would leave between two reports"

    ui = make_uinput(calib)
    ui_keys = make_keys_uinput()
    fd = os.open(node, os.O_RDONLY | os.O_NONBLOCK)
    log(f"driver: reading pen on {node}")

    btn_node = find_hidraw(BUTTON_INTERFACE)
    btn_fd = -1
    if btn_node:
        try:
            btn_fd = os.open(btn_node, os.O_RDONLY | os.O_NONBLOCK)
            log(f"driver: reading buttons on {btn_node}")
        except OSError as exc:
            log(f"driver: cannot open {btn_node} ({exc}); buttons disabled")
    else:
        log("driver: interface 2 not found; buttons disabled")

    express_codes = [getattr(e, name) for name in EXPRESS_KEY_NAMES]
    pen_button_codes = {bit: getattr(e, name) for bit, name in PEN_BUTTON_BITS.items()}

    in_proximity = False
    last_report = 0.0
    last = {}
    key_mask = 0
    wrong_mode = 0
    retoggles = 0

    def emit(code_type, code, value) -> bool:
        assert code_type in (e.EV_KEY, e.EV_ABS), f"emit: the pen was created without type {code_type}"
        assert code_type != e.EV_KEY or value in (0, 1), f"emit: key {code} is up or down, not {value}"
        if last.get((code_type, code)) == value:
            return False
        last[(code_type, code)] = value
        ui.write(code_type, code, value)
        return True

    def leave_proximity():
        """Put the tool down cleanly. Also used when the pad just goes quiet."""
        emit(e.EV_KEY, e.BTN_TOUCH, 0)
        emit(e.EV_ABS, e.ABS_PRESSURE, 0)
        for code in (e.BTN_STYLUS, e.BTN_STYLUS2, e.BTN_TOOL_PEN, e.BTN_TOOL_RUBBER):
            emit(e.EV_KEY, code, 0)
        held = [code for (kind, code), value in last.items() if kind == e.EV_KEY and value]
        assert not held, f"leave_proximity: {held} stay down without a tool"
        ui.syn()

    def keys_set(mask: int) -> None:
        """Press and release the pad keys so exactly those in mask are held."""
        nonlocal key_mask
        assert mask >= 0, f"keys_set: {mask} holds endless keys"
        assert mask < 1 << len(express_codes), f"keys_set: {mask:#x} holds a key the pad lacks"
        changed = mask ^ key_mask
        if not changed:
            return
        for index, code in enumerate(express_codes):
            if changed & (1 << index):
                ui_keys.write(e.EV_KEY, code, 1 if mask & (1 << index) else 0)
        ui_keys.syn()
        key_mask = mask

    def close_buttons(why: str) -> None:
        nonlocal btn_fd
        assert btn_fd >= 0, f"close_buttons: closed twice, the second time as {why}"
        log(f"driver: {why}; buttons disabled")
        keys_set(0)
        assert key_mask == 0, f"close_buttons: {key_mask:#x} stays pressed, nothing would release it"
        os.close(btn_fd)
        btn_fd = -1

    def retoggle(why: str) -> None:
        """Count a report that says the pad left report-9 mode; past WRONG_MODE_LIMIT, handshake again."""
        nonlocal wrong_mode, retoggles
        wrong_mode += 1
        assert wrong_mode <= WRONG_MODE_LIMIT, f"retoggle: {wrong_mode} wrong reports without a handshake"
        assert retoggles <= MAX_RETOGGLES, f"retoggle: {retoggles} handshakes, at most {MAX_RETOGGLES}"
        if wrong_mode < WRONG_MODE_LIMIT:
            return
        wrong_mode = 0
        if retoggles >= MAX_RETOGGLES or btn_node is None:
            return
        retoggles += 1
        log(f"driver: {why}; re-toggling the pen mode ({retoggles}/{MAX_RETOGGLES})")
        unlock(btn_node)

    def handle_buttons(data):
        """Decode report id 1 into stylus buttons and pad keys."""
        assert data[0] == BUTTON_REPORT_ID, f"handle_buttons: report {data[0]} holds no buttons"
        assert len(data) >= BUTTON_REPORT_LEN, f"handle_buttons: {len(data)} bytes are half a report"
        pen_changed = [
            emit(e.EV_KEY, code, 1 if data[offset] & bit else 0) for (offset, bit), code in pen_button_codes.items()
        ]
        if any(pen_changed):
            ui.syn()
        keys_set(sum(1 << index for index, (offset, bit) in enumerate(EXPRESS_KEY_BITS) if data[offset] & bit))

    try:
        while True:
            watch = [fd] + ([btn_fd] if btn_fd >= 0 else [])
            timeout = max(0.0, last_report + PROXIMITY_TIMEOUT_S - time.monotonic()) if in_proximity else None
            ready, _, _ = select.select(watch, [], [], timeout)

            if btn_fd in ready:
                try:
                    data = os.read(btn_fd, HIDRAW_READ_BYTES)
                    if not data:
                        close_buttons("button node reached end of file")
                    elif data[0] == BUTTON_REPORT_ID and len(data) >= BUTTON_REPORT_LEN:
                        handle_buttons(data)
                    elif data[0] == SLEEP_PEN_REPORT_ID:
                        retoggle("interface 2 is sending the sleep-mode pen")
                except OSError as exc:
                    if exc.errno not in (errno.EAGAIN, errno.EINTR):
                        close_buttons(f"button read failed ({exc})")

            if fd not in ready:
                if in_proximity and time.monotonic() - last_report > PROXIMITY_TIMEOUT_S:
                    in_proximity = False
                    leave_proximity()
                if not os.path.exists(node):
                    log("driver: device went away")
                    return 0
                continue

            try:
                data = os.read(fd, HIDRAW_READ_BYTES)
            except OSError as exc:
                if exc.errno in (errno.EAGAIN, errno.EINTR):
                    continue
                log(f"driver: read failed ({exc}), device probably unplugged")
                if in_proximity:
                    leave_proximity()
                return 0

            if not data:
                log("driver: pen node reached end of file")
                if in_proximity:
                    leave_proximity()
                return 0

            if len(data) < PEN_REPORT_LEN:
                continue
            if data[0] != PEN_REPORT_ID:
                retoggle(f"interface 1 is sending report id {data[0]}, not {PEN_REPORT_ID}")
                continue

            wrong_mode = retoggles = 0
            last_report = time.monotonic()
            status = data[1]
            raw_x, raw_y, raw_pressure = struct.unpack_from("<HHH", data, 2)
            tilt_x = struct.unpack_from("b", data, 8)[0]
            tilt_y = struct.unpack_from("b", data, 9)[0]

            if not status & IN_RANGE_BIT:
                if in_proximity:
                    in_proximity = False
                    leave_proximity()
                continue

            in_proximity = True
            tip_down = bool(status & TIP_BIT)
            eraser = bool(status & ERASER_BIT)

            emit(e.EV_KEY, e.BTN_TOOL_PEN, 0 if eraser else 1)
            emit(e.EV_KEY, e.BTN_TOOL_RUBBER, 1 if eraser else 0)

            emit(e.EV_ABS, e.ABS_X, scale(raw_x, calib["x_min"], calib["x_max"]))
            emit(e.EV_ABS, e.ABS_Y, scale(raw_y, calib["y_min"], calib["y_max"]))
            emit(e.EV_ABS, e.ABS_PRESSURE, pressure_for(tip_down, raw_pressure))
            emit(e.EV_ABS, e.ABS_TILT_X, tilt_x)
            emit(e.EV_ABS, e.ABS_TILT_Y, tilt_y)
            emit(e.EV_KEY, e.BTN_TOUCH, 1 if tip_down else 0)
            ui.syn()
    except KeyboardInterrupt:
        return 0
    finally:
        keys_set(0)
        if btn_fd >= 0:
            os.close(btn_fd)
        os.close(fd)
        ui_keys.close()
        ui.close()


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument(
        "--calibrate",
        type=float,
        metavar="SECONDS",
        nargs="?",
        const=20.0,
        help="measure the usable axis range and store it",
    )
    ap.add_argument("--calibration", default=CALIB_PATH, help="calibration file path")
    ap.add_argument("--wait", type=float, default=15.0, help="seconds to wait for the device to appear")
    ap.add_argument("--no-unlock", action="store_true", help="skip the sleep-mode handshake")
    args = ap.parse_args()
    assert PEN_INTERFACE != BUTTON_INTERFACE, "main: pen and buttons speak on two interfaces"
    assert BUTTON_REPORT_LEN <= HIDRAW_READ_BYTES, "main: one read cuts a button report"

    if not args.no_unlock:
        iface2 = wait_for_hidraw(BUTTON_INTERFACE, args.wait)
        if not iface2:
            log("no tablet on USB interface 2; is it plugged in?")
            return 1
        unlock(iface2)
        time.sleep(UNLOCK_SETTLE_S)

    iface1 = wait_for_hidraw(PEN_INTERFACE, args.wait)
    if not iface1:
        log("no tablet on USB interface 1 after unlock")
        return 1

    if args.calibrate is not None:
        return calibrate(iface1, args.calibrate, args.calibration)

    return run(iface1, load_calibration(args.calibration))


if __name__ == "__main__":
    sys.exit(main())
