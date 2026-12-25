#!/usr/bin/env -S nu --no-config-file
# Pastes into the focused window once the clipboard panel closed: ctrl+shift+v in a terminal, ctrl+v elsewhere.

use std/assert

# the panel's layer gives the keyboard back to the window under it after it unmaps
const FOCUS_SETTLE = 150ms
const TERMINAL_CLASSES = [com.mitchellh.ghostty kitty]

def main []: nothing -> nothing {
    assert ($env.WAYLAND_DISPLAY? | is-not-empty) "paste: no wayland session, wtype has no window to type into"
    sleep $FOCUS_SETTLE
    let class = try { ^hyprctl -j activewindow | from json | get class? } catch { null }
    if $class == null { return }
    assert (($class | describe) == string) $"paste: a window class is a name, got ($class | to nuon)"
    if $class in $TERMINAL_CLASSES {
        ^wtype -M ctrl -M shift v -m shift -m ctrl
    } else {
        ^wtype -M ctrl v -m ctrl
    }
}
