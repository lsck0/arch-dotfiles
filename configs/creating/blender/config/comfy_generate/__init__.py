"""Sidebar panel (View3D > N > Generate) over the comfy-gen command (llm/comfyui).

Texture: a prompt becomes a seamless PBR set, box-projected onto the selected meshes, so no UVs are needed.
Mesh: a prompt or an image file becomes a Hunyuan3D mesh, imported at the cursor.
comfy-gen runs in a thread; a timer picks its result up on Blender's main thread.
"""

import json
import os
import subprocess
import threading

import bpy

COMFY_GEN = os.path.expanduser("~/.local/bin/comfy-gen")
POLL_S = 0.5
# box projection's seam softening and the texture's world size: one tile per this many metres
BOX_BLEND = 0.25
TILE_M = 1.0
# what comfy-gen's --json names per kind; each but dir is a file
RESULT_KEYS = {"texture": ("dir", "albedo", "roughness", "normal"), "3d": ("mesh",)}
MESH_SUFFIXES = (".glb", ".gltf")

assert os.path.isabs(COMFY_GEN), f"comfy_generate: no home dir, {COMFY_GEN} depends on where blender started"
assert POLL_S > 0, "comfy_generate: the timer would never let blender draw"
assert 0 <= BOX_BLEND <= 1, f"comfy_generate: BOX_BLEND {BOX_BLEND} is no share of a side"
assert TILE_M > 0, f"comfy_generate: a tile of {TILE_M} m"

_job = {"thread": None, "result": None, "error": None, "kind": None, "targets": []}


def _result_parse(kind, text):
    """The result comfy-gen prints as its last line, checked: another program wrote it."""
    lines = text.strip().splitlines()
    if not lines:
        raise ValueError("comfy-gen printed no result")
    result = json.loads(lines[-1])
    if not isinstance(result, dict):
        raise ValueError(f"comfy-gen printed no record: {lines[-1]}")
    for key in RESULT_KEYS[kind]:
        if not os.path.exists(result.get(key, "")):
            raise ValueError(f"comfy-gen left no {key}")
    return result


def _run(kind, args):
    try:
        if args[0].startswith("-"):
            raise ValueError("a prompt cannot start with a dash, comfy-gen reads it as an option")
        out = subprocess.run([COMFY_GEN, kind, "--json", *args], capture_output=True, text=True, check=False)
        if out.returncode != 0:
            # a nu `error make` ends in a frame footer and progress lines precede it: the last line naming comfy-gen
            lines = out.stderr.strip().splitlines() or ["comfy-gen failed"]
            named = [line for line in lines if "comfy-gen:" in line]
            _job["error"] = (named or lines)[-1].split("comfy-gen:", 1)[-1].strip()
        else:
            _job["result"] = _result_parse(kind, out.stdout)
    except (OSError, ValueError) as e:
        _job["error"] = str(e)


def _image(path, colorspace):
    assert os.path.isabs(path), f"comfy_generate: blender reads {path} beside the open file"
    img = bpy.data.images.load(path, check_existing=True)
    if min(img.size) == 0:
        raise RuntimeError(f"no picture in {path}")
    img.colorspace_settings.name = colorspace
    return img


def _material(result, name):
    assert set(RESULT_KEYS["texture"]) <= result.keys(), f"comfy_generate: no pbr set in {sorted(result)}"
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True

    nodes, links = mat.node_tree.nodes, mat.node_tree.links
    bsdf = nodes.get("Principled BSDF")
    if bsdf is None:
        raise RuntimeError("a new material has no Principled BSDF")
    coords = nodes.new("ShaderNodeTexCoord")
    mapping = nodes.new("ShaderNodeMapping")
    mapping.inputs["Scale"].default_value = (1.0 / TILE_M,) * 3
    links.new(coords.outputs["Object"], mapping.inputs["Vector"])

    def tex(path, colorspace, y):
        assert colorspace in ("sRGB", "Non-Color"), f"comfy_generate: blender has no colorspace {colorspace}"
        node = nodes.new("ShaderNodeTexImage")
        node.image = _image(path, colorspace)
        node.projection = "BOX"
        node.projection_blend = BOX_BLEND
        node.location = (-500, y)
        links.new(mapping.outputs["Vector"], node.inputs["Vector"])
        return node

    links.new(tex(result["albedo"], "sRGB", 300).outputs["Color"], bsdf.inputs["Base Color"])
    links.new(tex(result["roughness"], "Non-Color", 0).outputs["Color"], bsdf.inputs["Roughness"])

    normal_map = nodes.new("ShaderNodeNormalMap")
    normal_map.location = (-200, -300)
    links.new(tex(result["normal"], "Non-Color", -300).outputs["Color"], normal_map.inputs["Color"])
    links.new(normal_map.outputs["Normal"], bsdf.inputs["Normal"])
    coords.location, mapping.location = (-1100, 0), (-800, 0)

    for socket in ("Base Color", "Roughness", "Normal"):
        assert bsdf.inputs[socket].is_linked, f"comfy_generate: {socket} of {name} took no texture"
    return mat


def _finish():
    if _job["thread"] is not None and _job["thread"].is_alive():
        return POLL_S

    scene = bpy.context.scene
    _job["thread"] = None

    if _job["error"]:
        scene.comfy_status = "failed: " + _job["error"]
        return None

    result = _job["result"]

    # an exception here would end the timer silently and leave the status at "generating"
    try:
        assert result is not None, "comfy-gen ended without a result or an error"
        if _job["kind"] == "texture":
            assert _job["targets"], "the texture has lost its meshes"
            assert os.path.basename(result["dir"]), f"{result['dir']} names no texture"
            textured = 0
            mat = _material(result, "gen-" + os.path.basename(result["dir"]))
            for name in _job["targets"]:
                obj = bpy.data.objects.get(name)
                if obj is not None and obj.type == "MESH":
                    obj.data.materials.clear()
                    obj.data.materials.append(mat)
                    textured += 1
            if textured == 0:
                raise RuntimeError("the selected meshes are gone")
            scene.comfy_status = "textured: " + os.path.basename(result["dir"])
        else:
            assert result["mesh"].endswith(MESH_SUFFIXES), f"no gltf mesh: {result['mesh']}"
            bpy.ops.import_scene.gltf(filepath=result["mesh"])
            scene.comfy_status = "imported: " + os.path.basename(result["mesh"])
    except (AssertionError, KeyError, RuntimeError) as e:
        scene.comfy_status = f"failed: {e}"
    return None


def _busy():
    # opening another file drops the timer, and with it the only thing that clears the thread
    thread = _job["thread"]
    assert thread is None or _job["kind"] in RESULT_KEYS, f"comfy_generate: a {_job['kind']} job was started"
    return thread is not None and (thread.is_alive() or bpy.app.timers.is_registered(_finish))


def _start(kind, args, targets=()):
    assert kind in RESULT_KEYS, f"comfy_generate: comfy-gen makes no {kind}"
    assert args and args[0].strip(), f"comfy_generate: a {kind} from nothing"
    assert targets or kind != "texture", "comfy_generate: a texture without a mesh to put it on"
    # two threads would write one _job
    assert not _busy(), "comfy_generate: a job is still running"
    _job.update(result=None, error=None, kind=kind, targets=list(targets))
    _job["thread"] = threading.Thread(target=_run, args=(kind, args), daemon=True)
    _job["thread"].start()
    assert _job["thread"].daemon, "comfy_generate: blender could not quit while comfy-gen runs"
    bpy.app.timers.register(_finish, first_interval=POLL_S)


class COMFY_OT_texture(bpy.types.Operator):
    bl_idname = "comfy.texture"
    bl_label = "Texture Selected"
    bl_description = "Generate a seamless PBR texture from the prompt and put it on the selected meshes"

    @classmethod
    def poll(cls, context):
        return (
            not _busy()
            and context.scene.comfy_prompt.strip()
            and any(o.type == "MESH" for o in context.selected_objects)
        )

    def execute(self, context):
        targets = [o.name for o in context.selected_objects if o.type == "MESH"]
        _start("texture", [context.scene.comfy_prompt], targets)
        context.scene.comfy_status = "generating texture..."
        return {"FINISHED"}


class COMFY_OT_mesh(bpy.types.Operator):
    bl_idname = "comfy.mesh"
    bl_label = "Generate Mesh"
    bl_description = "Generate a mesh from the image file if one is set, else from the prompt, and import it"

    @classmethod
    def poll(cls, context):
        scene = context.scene
        return not _busy() and (scene.comfy_prompt.strip() or scene.comfy_image)

    def execute(self, context):
        scene = context.scene
        image = bpy.path.abspath(scene.comfy_image) if scene.comfy_image else ""
        if image and not os.path.isfile(image):
            self.report({"ERROR"}, "no image at " + image)
            return {"CANCELLED"}

        # an unsaved file has no dir for a relative path, comfy-gen would take it for a prompt
        assert not image or os.path.isabs(image), f"comfy_generate: {image} is relative to no file"
        _start("3d", [image or scene.comfy_prompt])
        scene.comfy_status = "generating mesh (minutes)..."
        return {"FINISHED"}


class COMFY_PT_panel(bpy.types.Panel):
    bl_space_type = "VIEW_3D"
    bl_region_type = "UI"
    bl_category = "Generate"
    bl_label = "Comfy Generate"

    def draw(self, context):
        scene, layout = context.scene, self.layout
        layout.prop(scene, "comfy_prompt", text="")
        layout.operator(COMFY_OT_texture.bl_idname, icon="TEXTURE")
        layout.separator()
        layout.prop(scene, "comfy_image", text="Image")
        layout.operator(COMFY_OT_mesh.bl_idname, icon="MESH_MONKEY")

        if scene.comfy_status:
            layout.label(text=scene.comfy_status)


CLASSES = (COMFY_OT_texture, COMFY_OT_mesh, COMFY_PT_panel)


def register():
    # blender only warns about a class it cannot name, and its button does nothing
    assert all("_OT_" in cls.__name__ or "_PT_" in cls.__name__ for cls in CLASSES), "comfy_generate: a class name"
    operators = [cls.bl_idname for cls in CLASSES if "_OT_" in cls.__name__]
    assert len(set(operators)) == len(operators), f"comfy_generate: two operators share an id in {operators}"
    bpy.types.Scene.comfy_prompt = bpy.props.StringProperty(name="Prompt", description="What to generate")
    bpy.types.Scene.comfy_image = bpy.props.StringProperty(
        name="Image", subtype="FILE_PATH", description="Reference image for a mesh; empty uses the prompt"
    )
    bpy.types.Scene.comfy_status = bpy.props.StringProperty(name="Status")

    for cls in CLASSES:
        bpy.utils.register_class(cls)
        assert cls.is_registered, f"comfy_generate: blender did not take {cls.__name__}"


def unregister():
    assert hasattr(bpy.types.Scene, "comfy_status"), "comfy_generate: unregistered twice"
    for cls in reversed(CLASSES):
        bpy.utils.unregister_class(cls)
    del bpy.types.Scene.comfy_prompt, bpy.types.Scene.comfy_image, bpy.types.Scene.comfy_status
