# ruff: noqa: F821  # qutebrowser injects `config` and `c` into this file's namespace at load time
import json
import os

config.load_autoconfig()

_wal_dir = os.path.join(os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache"), "wal")


def _json_load(path, default):
    assert isinstance(default, dict), f"{path} is merged over a table of defaults, not {default!r}"
    assert path.endswith(".json"), f"{path} is no json file"
    try:
        with open(path) as f:
            return default | json.load(f)
    except OSError, ValueError, TypeError:
        return default


_fb = {
    "special": {"background": "#1f2430", "foreground": "#cbccc6"},
    "colors": {"color0": "#232834", "color1": "#ff3333", "color2": "#bae67e", "color4": "#73d0ff", "color8": "#5c6773"},
}
_wal = _json_load(os.path.join(_wal_dir, "colors.json"), _fb)
# the metrics a theme set (configs/core/wallust), its defaults when the file is missing or invalid
_style = _json_load(os.path.expanduser("~/.config/dotfiles/style.json"), {"light_luminance": 0.4, "radius_px": 2})
# the font a theme or toggle-font set (configs/core/wallust/scripts/font.nu), its defaults when unset
_font = _json_load(os.path.join(_wal_dir, "font.json"), {"family": "Kode Mono", "ui_size": 11})
# the chrome roles the theme verb conditioned from the palette (mod.nu chrome-colors), the raw slots without it
_chrome = _json_load(os.path.join(_wal_dir, "qutebrowser-colors.json"), {})


def _c(section, key):
    assert key in _fb.get(section, {}), f"{section}.{key} has no fallback, a palette without it stops this file"
    return _wal.get(section, {}).get(key) or _fb[section][key]


def _role(name, section, key):
    assert name == name.lower(), f"the theme verb writes its roles in lower case, not {name}"
    return _chrome.get(name) or _c(section, key)


bg = _role("bg", "special", "background")
bg_alt = _role("bg_alt", "colors", "color0")
fg = _role("fg", "special", "foreground")


def _luminance(hex_color):
    h = hex_color.lstrip("#")
    try:
        channels = [int(h[i : i + 2], 16) / 255 for i in (0, 2, 4)]
    except ValueError, IndexError:
        return 0.0
    r, g, b = (x / 12.92 if x <= 0.03928 else ((x + 0.055) / 1.055) ** 2.4 for x in channels)
    assert abs(0.2126 + 0.7152 + 0.0722 - 1) < 1e-9, "white has a luminance of 1"
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def _is_light(hex_color):
    assert _luminance(_fb["special"]["background"]) < 0.4, "the page before the first theme is a dark one"
    assert _luminance("#ffffff") > 0.99, "white reads as dark"
    return _luminance(hex_color) >= _style["light_luminance"]


accent = _role("accent", "colors", "color4")
blue = _c("colors", "color4")
green = _role("green", "colors", "color2")
red = _role("red", "colors", "color1")
comment = _role("muted", "colors", "color8")
sel = _role("selection_bg", "colors", "color8")
sel_fg = _role("selection_fg", "special", "foreground")
sel_match = _role("selection_match", "colors", "color4")
hint_bg = _role("hint_bg", "colors", "color4")
hint_fg = _role("hint_fg", "special", "background")
hint_match = _role("hint_match", "colors", "color1")

c.colors.completion.fg = fg
c.colors.completion.odd.bg = bg
c.colors.completion.even.bg = bg_alt
c.colors.completion.category.bg = bg
c.colors.completion.category.fg = accent
c.colors.completion.category.border.top = bg
c.colors.completion.category.border.bottom = bg
c.colors.completion.item.selected.bg = sel
c.colors.completion.item.selected.fg = sel_fg
c.colors.completion.item.selected.border.top = sel
c.colors.completion.item.selected.border.bottom = sel
c.colors.completion.item.selected.match.fg = sel_match
c.colors.completion.match.fg = accent
c.colors.completion.scrollbar.fg = fg
c.colors.completion.scrollbar.bg = bg

c.colors.statusbar.normal.bg = bg
c.colors.statusbar.normal.fg = fg
c.colors.statusbar.insert.bg = green
c.colors.statusbar.insert.fg = bg
c.colors.statusbar.command.bg = bg
c.colors.statusbar.command.fg = fg
c.colors.statusbar.url.fg = fg
c.colors.statusbar.url.success.https.fg = green
c.colors.statusbar.url.hover.fg = blue
c.colors.statusbar.progress.bg = accent

c.colors.tabs.bar.bg = bg
c.colors.tabs.odd.bg = bg_alt
c.colors.tabs.even.bg = bg_alt
c.colors.tabs.odd.fg = comment
c.colors.tabs.even.fg = comment
c.colors.tabs.selected.odd.bg = bg
c.colors.tabs.selected.even.bg = bg
c.colors.tabs.selected.odd.fg = accent
c.colors.tabs.selected.even.fg = accent
c.colors.tabs.indicator.start = blue
c.colors.tabs.indicator.stop = green

c.colors.hints.bg = hint_bg
c.colors.hints.fg = hint_fg
c.colors.hints.match.fg = hint_match
c.hints.border = "0px"
c.hints.radius = _style["radius_px"]

c.colors.messages.error.bg = red
c.colors.messages.error.fg = bg
c.colors.messages.warning.bg = hint_bg
c.colors.messages.warning.fg = hint_fg
c.colors.messages.info.bg = bg
c.colors.messages.info.fg = fg

c.tabs.position = "@TABS_POSITION@"
c.tabs.show = "@TABS_SHOW@"
c.tabs.indicator.width = 2
c.statusbar.show = "@STATUSBAR_SHOW@"
c.scrolling.smooth = True
c.fonts.default_family = _font["family"]
c.fonts.default_size = f"{_font['ui_size']}pt"
c.fonts.hints = f"bold {_font['ui_size']}pt default_family"

c.colors.webpage.preferred_color_scheme = "light" if _is_light(bg) else "dark"
c.colors.webpage.bg = bg

_startpage = "file://" + os.path.expanduser("~/.config/qutebrowser/startpage.html")
c.url.start_pages = [_startpage]
c.url.default_page = _startpage
config.set("content.local_content_can_access_remote_urls", True, _startpage)
# explicit: once the page has a per-url setting, qtwebengine drops this default and links.js never loads
config.set("content.local_content_can_access_file_urls", True, _startpage)

c.url.searchengines = {
    "DEFAULT": "@SEARCH@",
    "ddg": "https://duckduckgo.com/?q={}",
    "g": "https://www.google.com/search?q={}",
    "ap": "https://archlinux.org/packages/?q={}",
    "aur": "https://aur.archlinux.org/packages?K={}",
    "aw": "https://wiki.archlinux.org/?search={}",
    "gh": "https://github.com/search?q={}",
    "nlab": "https://ncatlab.org/nlab/search?query={}",
    "tw": "https://www.twitch.tv/search?term={}",
    "w": "https://en.wikipedia.org/w/index.php?search={}",
    "yt": "https://youtube.com/results?search_query={}",
}

assert all("{}" in url for url in c.url.searchengines.values()), "a search engine that drops the query"
assert "DEFAULT" in c.url.searchengines, "qutebrowser refuses engines without a DEFAULT"
assert all(url.startswith("https://") for url in list(c.url.searchengines.values())[1:]), "a query sent in the clear"

c.content.webrtc_ip_handling_policy = "default-public-interface-only"
c.content.cookies.accept = "no-3rdparty"
c.content.blocking.method = "both"

config.bind("J", "tab-prev")
config.bind("K", "tab-next")

config.bind("<Alt+x>", "tab-close")
config.bind("<Alt+c>", "open -t")
for i in range(1, 10):
    config.bind(f"<Alt+{i}>", f"tab-focus {i}")

config.bind(",v", "mode-enter passthrough")

config.bind("y", "yank selection", mode="caret")
config.bind("Y", "yank selection", mode="caret")
