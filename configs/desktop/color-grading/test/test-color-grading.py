#!/usr/bin/env python3
"""Offline tests for color-grading.py: its color math, its wire strings, and `set` and `status` over scratch state."""

import importlib.util
import json
import os
import random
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
        self.assertEqual(cg.ctm_compose(off), cg.IDENTITY)
        ramp = struct.unpack("=256H", cg.ramp_create(256, off.preset.curve)[:512])
        self.assertEqual((ramp[0], ramp[-1]), (0, cg.RAMP_VALUE_MAX))
        self.assertEqual(list(ramp), [i * 257 for i in range(256)])

    def test_every_preset_fills_every_lut_size(self):
        for preset in cg.PRESETS.values():
            for size in LUT_SIZES:
                self.assertEqual(len(cg.ramp_create(size, preset.curve)), size * 6, (preset.name, size))

    def test_the_warmer_whitepoint_wins(self):
        def blue(preset, nightlight):
            return cg.ctm_compose(cg.Settings(cg.PRESETS[preset], nightlight, 4000, 100))[8]

        self.assertAlmostEqual(blue("warm-contrast", True), cg.matrix_for_kelvin(4000)[8])
        self.assertAlmostEqual(blue("warm-contrast", False), cg.matrix_for_kelvin(6000)[8])
        self.assertLess(blue("off", True), blue("off", False))

    def test_warmer_never_has_more_blue(self):
        blues = [cg.matrix_for_kelvin(k)[8] for k in range(cg.KELVIN_MIN, cg.KELVIN_MAX + 1, 100)]
        self.assertEqual(blues, sorted(blues))


class Wire(unittest.TestCase):
    def test_string_round_trip(self):
        for text in ("", "DP-2", "hyprland_ctm_control_manager_v1", "\u00e4\u00f6"):
            payload = b"\0" * 4 + cg.wire_string(text)
            self.assertEqual(len(payload) % 4, 0)
            self.assertEqual(cg.wire_string_decode(payload, 4), (text, len(payload)))

    def test_a_malformed_string_is_a_protocol_error(self):
        source = random.Random(1)
        good = cg.wire_string("DP-2")
        cases = [good[:n] for n in range(len(good))] + [source.randbytes(source.randrange(24)) for _ in range(2000)]
        for payload in cases:
            try:
                _, end = cg.wire_string_decode(payload, 0)
                self.assertLessEqual(end, len(payload) + 3, payload)
            except cg.ProtocolError:
                pass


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

    def grading(self, *args):
        return subprocess.run([sys.executable, "-I", "-B", SCRIPT, *args], env=self.env, capture_output=True, text=True)

    def status(self):
        run = self.grading("status")
        self.assertEqual(run.returncode, 0, run.stderr)
        return json.loads(run.stdout)

    def test_set_reads_back(self):
        for key, value in (("preset", "reading"), ("nightlight", "on"), ("kelvin", "3000"), ("brightness", "80")):
            self.assertEqual(self.grading("set", key, value).returncode, 0)
            self.assertEqual(self.grading("get", key).stdout.strip(), value)

    def test_brightness_steps_stay_visible(self):
        for value, want in (("-20", 80), ("+300", cg.BRIGHTNESS_PERCENT_MAX), ("0", cg.BRIGHTNESS_PERCENT_MIN)):
            self.assertEqual(self.grading("set", "brightness", "--", value).returncode, 0, value)
            self.assertEqual(self.status()["brightness"], want)

    def test_a_bad_value_is_refused_and_changes_nothing(self):
        before = self.status()
        for key, value in (("preset", "none"), ("nightlight", "yes"), ("kelvin", "100"), ("brightness", "x")):
            self.assertEqual(self.grading("set", key, value).returncode, 2, key)
        self.assertEqual(self.status(), before)

    def test_a_corrupt_state_file_falls_back(self):
        os.makedirs(self.state)
        with open(os.path.join(self.state, "preset"), "w") as fh:
            fh.write("gone\n")
        self.assertEqual(self.status()["preset"], cg.PRESET_DEFAULT.name)


if __name__ == "__main__":
    unittest.main()
