wallpaper='{wallpaper}'

background='{background}'
foreground='{foreground}'
cursor='{cursor}'

color0='{color0}'
color1='{color1}'
color2='{color2}'
color3='{color3}'
color4='{color4}'
color5='{color5}'
color6='{color6}'
color7='{color7}'
color8='{color8}'
color9='{color9}'
color10='{color10}'
color11='{color11}'
color12='{color12}'
color13='{color13}'
color14='{color14}'
color15='{color15}'

# fzf reads its colours at each start, so a theme switch reaches every open shell; the current line is the background
# on color12, the pair whose 4.5:1 every palette keeps (color0 is dark on many light themes)
export FZF_DEFAULT_OPTS_FILE="${{XDG_CACHE_HOME:-$HOME/.cache}}/wal/colors-fzf"

# guarded so a nested shell does not append the same entries again
if [ -z "$WAL_SHELL_COLORS" ]; then
    export WAL_SHELL_COLORS=1
    export LS_COLORS="${{LS_COLORS}}:su=30;41:ow=30;42:st=30;44:"
fi
