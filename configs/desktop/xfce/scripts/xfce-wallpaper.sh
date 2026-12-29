#!/bin/sh
# The theme's wallpaper on the X root window; --no-fehbg keeps feh from writing ~/.fehbg.
exec feh --no-fehbg --bg-fill "${XDG_CACHE_HOME:-$HOME/.cache}/wal/wallpaper"
