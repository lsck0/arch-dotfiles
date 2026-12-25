"""Blender's stock dark or light theme in the palette: greys move onto its background to text ramp, the stock accent
becomes its accent. Saved as the user's theme and as the preset `wallust`; the 3D viewport and the image views keep
the stock neutral backgrounds, so colours on them are judged against grey."""

import colorsys
import json
import os

import _rna_xml as rna_xml
import bpy

PRESET = "wallust"
PRESET_SUBDIR = "interface_theme"
PRESET_MENU = "USERPREF_MT_interface_theme_presets"
STOCK = {True: "Blender_Light", False: "Blender_Dark"}
# spaces whose background frames the picture being judged
NEUTRAL_SPACES = {"view_3d", "image_editor", "sequence_editor", "clip_editor"}
GREY_SATURATION_MAX = 0.15
ACCENT_SATURATION_MIN = 0.3
ACCENT_HUE_APART_MAX = 0.06
# a float colour read back from blender, compared to the one written
RGB_EPSILON = 1e-3

palette = json.loads(os.environ["BLENDER_THEME_PALETTE"])
assert palette.keys() >= {"light", "bg", "fg", "accent", "accent_text"}, f"blender: a palette of {sorted(palette)}"


def rgb_from_hex(text):
    assert text.startswith("#"), f"blender: {text} is no #rrggbb"
    assert len(text) == 7, f"blender: {text} is no #rrggbb, its last digits would be dropped"
    return [int(text[i : i + 2], 16) / 255 for i in (1, 3, 5)]


def rgb_mean(rgb):
    assert len(rgb) == 3, f"blender: {len(rgb)} channels, an alpha would brighten the mean"
    return sum(rgb) / 3


def rgb_equal(a, b):
    return all(abs(x - y) < RGB_EPSILON for x, y in zip(a[:3], b, strict=True))


def hue_apart(a, b):
    assert 0 <= a <= 1, f"blender: hue {a} is no part of a turn"
    distance = abs(a - b)
    assert distance <= 1, f"blender: hues {a} and {b} are more than a turn apart"
    return min(distance, 1 - distance)


bg = rgb_from_hex(palette["bg"])
fg = rgb_from_hex(palette["fg"])
accent = rgb_from_hex(palette["accent"])
accent_text = rgb_from_hex(palette["accent_text"])

stock = bpy.utils.preset_find(STOCK[palette["light"]], PRESET_SUBDIR, ext=".xml")
assert stock, f"blender: no stock theme {STOCK[palette['light']]}"
bpy.ops.script.execute_preset(filepath=stock, menu_idname=PRESET_MENU)
theme = bpy.context.preferences.themes[0]

stock_bg = rgb_mean(theme.properties.space.back)
stock_fg = rgb_mean(theme.properties.space.text)
assert stock_bg != stock_fg, f"blender: text as bright as its background in {stock}, the greys have no ramp"
stock_accent_hue = colorsys.rgb_to_hsv(*theme.user_interface.wcol_regular.inner_sel[:3])[0]


def recolor(color):
    rgb = list(color[:3])
    assert min(rgb) >= 0, f"blender: a stock colour below black: {rgb}"
    hue, saturation, _ = colorsys.rgb_to_hsv(*rgb)
    if saturation <= GREY_SATURATION_MAX:
        t = (rgb_mean(rgb) - stock_bg) / (stock_fg - stock_bg)
        return [min(1.0, max(0.0, b + t * (f - b))) for b, f in zip(bg, fg, strict=True)]
    if saturation >= ACCENT_SATURATION_MIN and hue_apart(hue, stock_accent_hue) <= ACCENT_HUE_APART_MAX:
        return accent
    return rgb


def walk(struct, skip=()):
    for prop in struct.bl_rna.properties:
        name = prop.identifier
        if name == "rna_type" or name in skip:
            continue
        value = getattr(struct, name)
        if prop.type == "POINTER" and hasattr(value, "bl_rna"):
            walk(value)
        elif prop.type == "FLOAT" and prop.subtype == "COLOR_GAMMA":
            value[:3] = recolor(value)


walk(theme.user_interface)
walk(theme.regions)
for space in theme.bl_rna.properties:
    struct = getattr(theme, space.identifier)
    if space.type == "POINTER" and hasattr(struct, "space"):
        walk(struct.space, skip={"back", "gradients"} if space.identifier in NEUTRAL_SPACES else ())

assert rgb_equal(theme.properties.space.back, bg), "blender: the stock background did not become the palette's"
assert rgb_equal(theme.user_interface.wcol_regular.inner_sel, accent), (
    "blender: the stock accent did not become the palette's"
)

# text on a selection in the accent
for prop in theme.user_interface.bl_rna.properties:
    widget = getattr(theme.user_interface, prop.identifier)
    if hasattr(widget, "inner_sel") and rgb_equal(widget.inner_sel, accent):
        widget.text_sel[:3] = accent_text

# the preferences name the theme in use by its file
directory = bpy.utils.user_resource("SCRIPTS", path=os.path.join("presets", PRESET_SUBDIR), create=True)
theme.filepath = os.path.join(directory, f"{PRESET}.xml")
rna_xml.xml_file_write(bpy.context, theme.filepath, getattr(bpy.types, PRESET_MENU).preset_xml_map)
assert os.path.isfile(theme.filepath), f"blender: no preset at {theme.filepath}"

bpy.context.preferences.is_dirty = True
bpy.ops.wm.save_userpref()
print(f"blender: theme {PRESET} saved")
