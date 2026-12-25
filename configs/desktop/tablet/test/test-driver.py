#!/usr/bin/env python3
"""Offline tests for tablet-driver.py.

The driver reads its two HID nodes with plain os.open/os.read, so a pair of
FIFOs stands in for the tablet and the whole report-handling path can be
exercised without the hardware. That includes cases that are awkward to
provoke by hand, like the pad waking up in the wrong pen mode.

    ./test-driver.py
"""

import importlib.util
import os
import shutil
import struct
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))

spec = importlib.util.spec_from_file_location("td", os.path.join(HERE, "..", "scripts", "tablet-driver.py"))
td = importlib.util.module_from_spec(spec)
spec.loader.exec_module(td)

from evdev import ecodes as e  # noqa: E402  (after the driver import, same dep)


class FakeUInput:
    """Records what the driver publishes, in order."""

    def __init__(self, name):
        assert name in ("pen", "keys"), f"FakeUInput: the driver makes no {name}"
        self.name = name
        self.closed = False
        self.events = []
        self.device = None

    def write(self, etype, code, value):
        assert not self.closed, f"{self.name}: {etype}/{code} written after the close"
        assert etype in (e.EV_KEY, e.EV_ABS), f"{self.name}: an event of type {etype}"
        assert isinstance(value, int), f"{self.name}: {etype}/{code} set to {value!r}"
        self.events.append((etype, code, value))

    def syn(self):
        assert not self.closed, f"{self.name}: synced after the close"
        assert self.events, f"{self.name}: synced before any event"

    def close(self):
        assert not self.closed, f"{self.name}: closed twice"
        self.closed = True

    def values(self, etype, code):
        assert code in e.bytype[etype], f"values: type {etype} has no code {code}, the list would always be empty"
        return [v for t, c, v in self.events if t == etype and c == code]


def pen_report(x, y, pressure, status=td.IN_RANGE_BIT, tilt=(0, 0)):
    assert 0 <= x <= td.RAW_MAX, f"pen_report: the pad sends no X of {x}"
    assert 0 <= y <= td.RAW_MAX, f"pen_report: the pad sends no Y of {y}"
    assert 0 <= pressure <= td.PRESSURE_MAX, f"pen_report: the pad sends no pressure of {pressure}"
    frame = struct.pack("<BBHHHbb", td.PEN_REPORT_ID, status, x, y, pressure, *tilt)
    assert len(frame) == td.PEN_REPORT_LEN, f"pen_report: {len(frame)} bytes, the driver skips it"
    return frame


def other_mode_report():
    """A report id 6 frame, the format the driver does not speak."""
    frame = bytes([6, 0x00, 0xA7, 0x0E, 0x5B, 0x05, 0x3F, 0x06, 0x12, 0x02, 0x05, 0xFF]) + bytes(52)
    assert frame[0] != td.PEN_REPORT_ID, "other_mode_report: the driver reads this one"
    assert len(frame) == td.HIDRAW_READ_BYTES, f"other_mode_report: {len(frame)} bytes, the pad sends full reads"
    return frame


def button_report(mask4=0, mask5=0):
    frame = bytes([td.BUTTON_REPORT_ID, 0x80, 0xFF, 0x00, mask4, mask5, 0x00, 0x00])
    assert len(frame) == td.BUTTON_REPORT_LEN, f"button_report: {len(frame)} bytes, the driver skips it"
    return frame


def drive(pen_frames, button_frames=(), calib=None):
    """Run the driver against FIFOs, feed it frames, return what it published."""
    tmp = tempfile.mkdtemp(prefix="tablet-test-")
    pen_path = os.path.join(tmp, "pen")
    btn_path = os.path.join(tmp, "buttons")
    os.mkfifo(pen_path)
    os.mkfifo(btn_path)

    pen_ui, keys_ui = FakeUInput("pen"), FakeUInput("keys")
    unlocks = []

    orig_find, orig_unlock = td.find_hidraw, td.unlock
    orig_make, orig_make_keys = td.make_uinput, td.make_keys_uinput
    td.find_hidraw = lambda iface: btn_path if iface == td.BUTTON_INTERFACE else pen_path
    td.unlock = lambda node: (unlocks.append(node), True)[1]
    td.make_uinput = lambda c: pen_ui
    td.make_keys_uinput = lambda: keys_ui

    def feed(path, frames):
        assert path in (pen_path, btn_path), f"feed: nobody reads {path}"
        assert all(len(frame) <= td.HIDRAW_READ_BYTES for frame in frames), "feed: one report would read as two"
        with open(path, "wb", buffering=0) as handle:
            for frame in frames:
                # a fifo is a byte stream; one full read per frame keeps hidraw's one report per read
                handle.write(frame.ljust(td.HIDRAW_READ_BYTES, b"\0"))
                time.sleep(0.0005)
            time.sleep(1.0)
            if path == pen_path:
                os.unlink(pen_path)

    threads = [
        threading.Thread(target=feed, args=(pen_path, pen_frames), daemon=True),
        threading.Thread(target=feed, args=(btn_path, button_frames), daemon=True),
    ]

    for t in threads:
        t.start()

    code = None
    try:
        code = td.run(pen_path, calib or dict(td.DEFAULT_CALIB))
    finally:
        td.find_hidraw, td.unlock = orig_find, orig_unlock
        td.make_uinput, td.make_keys_uinput = orig_make, orig_make_keys
        for t in threads:
            t.join(timeout=2)
        shutil.rmtree(tmp, ignore_errors=True)

    assert code == 0, f"drive: the driver ended with {code}, systemd would restart it"
    assert pen_ui.closed, "drive: the driver left the pen device behind"
    assert keys_ui.closed, "drive: the driver left the key device behind"
    assert not any(t.is_alive() for t in threads), "drive: a feeder outlived the run and would feed the next"
    assert set(unlocks) <= {btn_path}, f"drive: the handshake went to {unlocks}, it belongs on interface 2"
    assert td.unlock is orig_unlock, "drive: the next test would unlock the fake"
    assert not os.path.exists(tmp), f"drive: {tmp} left behind"
    return pen_ui, keys_ui, unlocks


FAILURES = []
CHECKED = []


def check(name, cond, detail=""):
    assert name, "check: a failure nobody could name"
    assert name not in CHECKED, f"check: {name} twice, a failure would not say which"
    CHECKED.append(name)
    print(f"{'PASS' if cond else 'FAIL'}  {name}{'  -- ' + detail if detail and not cond else ''}")
    if not cond:
        FAILURES.append(name)


def test_pen_maps_across_full_range():
    calib = dict(td.DEFAULT_CALIB)
    assert calib["x_min"] > 0, "the squeezed X is what this test is about"
    frames = [
        pen_report(calib["x_min"], 0, 0),
        pen_report(calib["x_max"], td.RAW_MAX, 8000, td.IN_RANGE_BIT | td.TIP_BIT),
    ]

    pen, _, _ = drive(frames)
    xs = pen.values(e.EV_ABS, e.ABS_X)
    ys = pen.values(e.EV_ABS, e.ABS_Y)

    check("left edge of the pad maps to 0", xs and xs[0] == 0, f"got {xs}")
    check("right edge maps to the far side", xs and xs[-1] == td.OUT_MAX, f"got {xs}")
    check("Y uses its whole range", ys and ys[0] == 0 and ys[-1] == td.OUT_MAX, f"got {ys}")


def test_tip_drives_touch_and_pressure():
    assert not td.IN_RANGE_BIT & td.TIP_BIT, "a hovering pen would touch"
    frames = [
        pen_report(20000, 100, 29),  # hover: pressure above a light touch
        pen_report(20000, 100, 11, td.IN_RANGE_BIT | td.TIP_BIT),
    ]

    pen, _, _ = drive(frames)
    touch = pen.values(e.EV_KEY, e.BTN_TOUCH)
    pressure = pen.values(e.EV_ABS, e.ABS_PRESSURE)

    check("hover reports no contact", touch and touch[0] == 0, f"got {touch}")
    check("tip switch reports contact", 1 in touch, f"got {touch}")
    check("hover pressure is zero despite raw 29", pressure and pressure[0] == 0, f"got {pressure}")
    check("light touch outranks hover", max(pressure) >= td.TIP_FLOOR, f"got {pressure}")


def test_pen_lift_is_announced():
    """The pad usually just goes quiet; the driver has to end the stroke itself."""
    assert td.PROXIMITY_TIMEOUT_S < 1.0, "the fifo ends before the silence counts, feed keeps it open for 1 s"
    frames = [pen_report(20000, 100, 9000, td.IN_RANGE_BIT | td.TIP_BIT)]

    pen, _, _ = drive(frames)
    touch = pen.values(e.EV_KEY, e.BTN_TOUCH)
    tool = pen.values(e.EV_KEY, e.BTN_TOOL_PEN)

    check("tip is released when the pad falls silent", touch and touch[-1] == 0, f"got {touch}")
    check("proximity ends too", tool and tool[-1] == 0, f"got {tool}")


def test_wrong_pen_mode_recovers():
    """Report id 6 means the handshake toggled one step too far."""
    assert td.WRONG_MODE_LIMIT > 5, "the frames below would ask for two handshakes"
    frames = [other_mode_report() for _ in range(td.WRONG_MODE_LIMIT + 5)]
    frames += [pen_report(20000, 100, 0)]

    pen, _, unlocks = drive(frames)

    check("driver re-toggles the pen mode", len(unlocks) == 1, f"unlocked {len(unlocks)} times")
    check("and keeps working afterwards", pen.values(e.EV_ABS, e.ABS_X), "no position published")


def test_sleep_mode_after_resume_recovers():
    """A usb reset on resume puts the pen back on interface 2 as report id 5; interface 1 falls silent."""
    sleep_report = bytes([td.SLEEP_PEN_REPORT_ID, 0x40, 0x00, 0x08, 0x00, 0x08, 0x00, 0x00])
    assert sleep_report[0] not in (td.PEN_REPORT_ID, td.BUTTON_REPORT_ID), "a sleeping pad sends its own report"
    assert len(sleep_report) <= td.BUTTON_REPORT_LEN, "interface 2 sends no longer report"
    _, _, unlocks = drive([], [sleep_report for _ in range(td.WRONG_MODE_LIMIT + 5)])
    check("driver re-toggles a pad back in sleep mode", len(unlocks) == 1, f"unlocked {len(unlocks)} times")


def test_wrong_mode_does_not_toggle_forever():
    frames = [other_mode_report() for _ in range((td.MAX_RETOGGLES + 3) * td.WRONG_MODE_LIMIT)]
    assert len(frames) // td.WRONG_MODE_LIMIT > td.MAX_RETOGGLES, "too few frames to reach the bound"
    assert td.MAX_RETOGGLES > 1, "one handshake cannot tell a bound from a single try"
    _, _, unlocks = drive(frames)
    check(
        "re-toggling is bounded",
        len(unlocks) <= td.MAX_RETOGGLES,
        f"unlocked {len(unlocks)} times, limit {td.MAX_RETOGGLES}",
    )


def test_pen_buttons():
    assert td.PEN_BUTTON_BITS[5, 0x20] == "BTN_STYLUS", "the first report below is the lower button"
    assert td.PEN_BUTTON_BITS[5, 0x10] == "BTN_STYLUS2", "the third report below is the upper button"
    buttons = [button_report(mask5=0x20), button_report(), button_report(mask5=0x10), button_report()]
    pen, _, _ = drive([pen_report(20000, 100, 0)], buttons)

    def transitions(code):
        seq = pen.values(e.EV_KEY, code)
        assert set(seq) <= {0, 1}, f"transitions: a button is up or down: {seq}"
        while seq and seq[0] == 0:
            seq.pop(0)
        assert all(a != b for a, b in zip(seq, seq[1:], strict=False)), f"transitions: one state sent twice: {seq}"
        return seq

    lower, upper = transitions(e.BTN_STYLUS), transitions(e.BTN_STYLUS2)
    check("lower pen button presses and releases", lower[:2] == [1, 0], f"got {lower}")
    check("upper pen button presses and releases", upper[:2] == [1, 0], f"got {upper}")


def test_express_keys():
    buttons = []
    assert {offset for offset, _ in td.EXPRESS_KEY_BITS} == {4, 5}, "button_report fills bytes 4 and 5 only"
    assert len(td.EXPRESS_KEY_BITS) == 12, f"the pad has 12 keys, not {len(td.EXPRESS_KEY_BITS)}"

    for offset, bit in td.EXPRESS_KEY_BITS:
        buttons.append(button_report(**{f"mask{offset}": bit}))
        buttons.append(button_report())

    _, keys, _ = drive([pen_report(20000, 100, 0)], buttons)
    pressed = [c for t, c, v in keys.events if v == 1]
    expected = [getattr(e, n) for n in td.EXPRESS_KEY_NAMES]

    check(
        "all 12 express keys are distinct",
        sorted(pressed) == sorted(expected),
        f"got {len(set(pressed))} distinct of {len(expected)}",
    )

    for code in set(pressed):
        ups = len([1 for t, c, v in keys.events if c == code and v == 0])
        downs = len([1 for t, c, v in keys.events if c == code and v == 1])
        check(f"{e.KEY[code]} releases as often as it presses", ups == downs, f"{downs} down, {ups} up")


def test_no_key_sticks_when_several_are_held():
    assert {(4, 0x01), (4, 0x02)} <= set(td.EXPRESS_KEY_BITS), "the masks below hold two pad keys"
    assert td.EXPRESS_KEY_NAMES[0] != td.EXPRESS_KEY_NAMES[1], "two held keys would look like one"
    buttons = [button_report(mask4=0x01), button_report(mask4=0x03), button_report(mask4=0x02), button_report()]
    _, keys, _ = drive([pen_report(20000, 100, 0)], buttons)

    held = set()
    for _, code, value in keys.events:
        held.add(code) if value else held.discard(code)

    check("nothing is left held down", not held, f"still down: {held}")


def main():
    tests = [(name, fn) for name, fn in sorted(globals().items()) if name.startswith("test_")]
    assert tests, "main: no test left to run"
    for name, fn in tests:
        print(f"\n-- {name[5:].replace('_', ' ')}")
        before = len(CHECKED)
        fn()
        assert len(CHECKED) > before, f"main: {name} checked nothing"

    print()
    if FAILURES:
        print(f"{len(FAILURES)} failure(s): {', '.join(FAILURES)}")
        return 1

    print("all checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
