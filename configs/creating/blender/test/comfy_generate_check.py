"""The comfy_generate add-on without blender: a stand-in bpy, and a fake comfy-gen per case. argv: the add-on's parent
dir, a scratch dir."""

import json
import os
import sys
from unittest import mock

ADDON_PARENT, SCRATCH = sys.argv[1:]


class Stub:
    is_registered = True


bpy = mock.MagicMock()
bpy.types.Operator = bpy.types.Panel = Stub
bpy.app.timers.is_registered.return_value = False
bpy.data.images.load.return_value.size = (8, 8)
bpy.data.objects.get.return_value.type = "MESH"
sys.modules["bpy"] = bpy
sys.path.insert(0, ADDON_PARENT)

import comfy_generate as addon  # noqa: E402

files = {key: os.path.join(SCRATCH, f"{key}.png") for key in ("albedo", "roughness", "normal")}
for file in files.values():
    open(file, "w").close()
PBR = {"dir": SCRATCH, **files}
FAILED = "progress\nError: nu::shell::error\n  x comfy-gen: comfyui is not running\n    ----\n"

# name: kind, prompt, comfy-gen's stdout, stderr and exit code, the result, the error (a part of it)
CASES = {
    "a texture": ("texture", "moss", "50%\n" + json.dumps(PBR), "", 0, PBR, None),
    "its own error": ("texture", "moss", "", FAILED, 1, None, "comfyui is not running"),
    "an error without words": ("texture", "moss", "", "", 1, None, "comfy-gen failed"),
    "no output": ("3d", "a chair", "", "", 0, None, "printed no result"),
    "no json": ("3d", "a chair", "done", "", 0, None, "Expecting value"),
    "no record": ("3d", "a chair", "[]", "", 0, None, "printed no record"),
    "a mesh that is not there": ("3d", "a chair", '{"mesh": "/nonexistent.glb"}', "", 0, None, "left no mesh"),
    "a prompt read as an option": ("3d", "--open", '{"mesh": "/"}', "", 0, None, "cannot start with a dash"),
}


def comfy_gen_fake(stdout, stderr, code):
    file = os.path.join(SCRATCH, "comfy-gen")
    assert not any("'" in text for text in (stdout, stderr)), "the fake cannot quote this output"
    with open(file, "w") as script:
        script.write(f"#!/bin/sh\nprintf %s '{stdout}'\nprintf %s '{stderr}' >&2\nexit {code}\n")
    os.chmod(file, 0o755)
    assert os.access(file, os.X_OK), f"{file} cannot run"
    return file


for name, (kind, prompt, stdout, stderr, code, result, error) in CASES.items():
    addon.COMFY_GEN = comfy_gen_fake(stdout, stderr, code)
    addon._start(kind, [prompt], ["Cube"])
    addon._job["thread"].join()
    assert addon._job["result"] == result, f"{name}: result {addon._job['result']}, wants {result}"
    said = addon._job["error"]
    assert (said is None) if error is None else (error in said), f"{name}: error {said}, wants {error}"
    addon._finish()
    status = bpy.context.scene.comfy_status
    assert status.startswith("failed: " if error else "textured: "), f"{name}: the panel says {status}"

addon._start("texture", ["moss"], ["Cube"])
addon._job["thread"].join()
bpy.data.objects.get.return_value = None
addon._job.update(result=PBR, error=None)
addon._finish()
status = bpy.context.scene.comfy_status
assert status == "failed: the selected meshes are gone", f"no mesh left, and the panel says {status}"
