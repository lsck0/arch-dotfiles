#!/usr/bin/env python3
"""Offline tests for color-grading.py: its color math, its wire strings, and `set` and `status` over scratch state."""

import importlib.util
import json
import math
import os
import random
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scripts", "color-grading.py")

spec = importlib.util.spec_from_file_location("color_grading", SCRIPT)
cg = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = cg
spec.loader.exec_module(cg)

LUT_SIZES = (2, 256, 1024, 4096)


class ColorMath(unittest.TestCase):
    def test_off_changes_nothing(self):
        off = cg.Settings(cg.PRESETS["off"], False, cg.NIGHT_KELVIN_DEFAULT, 100)
        assert off.preset.curve == cg.CURVE_IDENTITY, off.preset
        ctm = cg.ctm_compose(off)
        assert ctm == cg.IDENTITY, ctm
        ramp = struct.unpack("=256H", cg.ramp_create(256, off.preset.curve)[:512])
        assert (ramp[0], ramp[-1]) == (0, cg.RAMP_VALUE_MAX), ramp
        assert list(ramp) == [i * 257 for i in range(256)], ramp

    def test_every_preset_fills_every_lut_size(self):
        for preset in cg.PRESETS.values():
            for size in LUT_SIZES:
                length = len(cg.ramp_create(size, preset.curve))
                assert length == size * 6, f"{preset.name} at {size} entries: {length} bytes"

    def test_the_warmer_whitepoint_wins(self):
        def blue(preset, nightlight):
            assert cg.PRESETS[preset].matrix == cg.IDENTITY, f"{preset}: its blue is not the whitepoint's alone"
            return cg.ctm_compose(cg.Settings(cg.PRESETS[preset], nightlight, 4000, 100))[8]

        night, day = blue("warm-contrast", True), blue("warm-contrast", False)
        assert math.isclose(night, cg.matrix_for_kelvin(4000)[8]), night
        assert math.isclose(day, cg.matrix_for_kelvin(6000)[8]), day
        assert blue("off", True) < blue("off", False), "night light over off is not warmer"

    def test_warmer_never_has_more_blue(self):
        blues = [cg.matrix_for_kelvin(k)[8] for k in range(cg.KELVIN_MIN, cg.KELVIN_MAX + 1, 100)]
        assert blues == sorted(blues), blues
        assert blues[0] < blues[-1], "the warmest white has as much blue as the coldest"


class Wire(unittest.TestCase):
    def test_string_round_trip(self):
        for text in ("", "DP-2", "hyprland_ctm_control_manager_v1", "\u00e4\u00f6"):
            payload = b"\0" * 4 + cg.wire_string(text)
            assert len(payload) % 4 == 0, f"{text!r}: {len(payload)} bytes"
            decoded = cg.wire_string_decode(payload, 4)
            assert decoded == (text, len(payload)), decoded

    def test_a_malformed_string_is_a_protocol_error(self):
        source = random.Random(1)
        good = cg.wire_string("DP-2")
        cases = [good[:n] for n in range(len(good))] + [source.randbytes(source.randrange(24)) for _ in range(2000)]
        refused = 0
        for payload in cases:
            try:
                _, end = cg.wire_string_decode(payload, 0)
                assert end <= len(payload) + 3, payload
            except cg.ProtocolError:
                refused += 1
        assert refused > len(cases) // 2, f"only {refused} of {len(cases)} malformed strings refused"


class Commands(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.state = os.path.join(scratch.name, "state", "color-grading")
        # `set` reloads the daemon through systemctl: a stand-in, never my running session's
        stub = os.path.join(scratch.name, "systemctl")
        with open(stub, "w") as fh:
            fh.write("#!/bin/sh\n")
        os.chmod(stub, 0o755)
        self.env = {
            "PATH": scratch.name,
            "XDG_STATE_HOME": os.path.join(scratch.name, "state"),
            "XDG_RUNTIME_DIR": os.path.join(scratch.name, "run"),
        }
        assert shutil.which("systemctl", path=self.env["PATH"]) == stub, "a set would reload the running daemon"

    def grading(self, *args):
        run = subprocess.run([sys.executable, "-I", "-B", SCRIPT, *args], env=self.env, capture_output=True, text=True)
        assert "Traceback" not in run.stderr, run.stderr
        return run

    def status(self):
        run = self.grading("status")
        assert run.returncode == 0, run.stderr
        return json.loads(run.stdout)

    def test_set_reads_back(self):
        for key, value in (("preset", "reading"), ("nightlight", "on"), ("kelvin", "3000"), ("brightness", "80")):
            run = self.grading("set", key, value)
            assert run.returncode == 0, f"{key}: {run.stderr}"
            got = self.grading("get", key).stdout.strip()
            assert got == value, f"{key}: set {value}, got {got}"

    def test_brightness_steps_stay_visible(self):
        for value, want in (("-20", 80), ("+300", cg.BRIGHTNESS_PERCENT_MAX), ("0", cg.BRIGHTNESS_PERCENT_MIN)):
            run = self.grading("set", "brightness", "--", value)
            assert run.returncode == 0, f"{value}: {run.stderr}"
            got = self.status()["brightness"]
            assert got == want, f"{value}: {got}, not {want}"

    def test_a_bad_value_is_refused_and_changes_nothing(self):
        before = self.status()
        assert before["preset"] == cg.PRESET_DEFAULT.name, before
        for key, value in (("preset", "none"), ("nightlight", "yes"), ("kelvin", "100"), ("brightness", "x")):
            run = self.grading("set", key, value)
            assert run.returncode == 2, f"{key} {value}: exit {run.returncode}"
        after = self.status()
        assert after == before, after

    def test_a_corrupt_state_file_falls_back(self):
        os.makedirs(self.state)
        with open(os.path.join(self.state, "preset"), "w") as fh:
            fh.write("gone\n")
        assert "gone" not in cg.PRESETS, "the corrupt name is a preset"
        preset = self.status()["preset"]
        assert preset == cg.PRESET_DEFAULT.name, preset
        stderr = self.grading("status").stderr
        assert "gone" in stderr, f"the bad value went unnamed: {stderr!r}"


if __name__ == "__main__":
    unittest.main()
