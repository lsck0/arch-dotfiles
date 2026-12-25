import bpy


def bridge_start():
    # the operator only reports a refusal, and nobody reads blender's console
    assert bpy.app.online_access, "blender-mcp: online access is off, rerun dot apply creating/blender"
    result = bpy.ops.blmcp.server_start()
    assert "FINISHED" in result, f"blender-mcp: the bridge did not start: {result}"


bpy.app.timers.register(bridge_start, first_interval=1.0)
