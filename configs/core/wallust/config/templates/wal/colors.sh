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

# guarded so a nested shell does not append the same entries again
if [ -z "$WAL_SHELL_COLORS" ]; then
    export WAL_SHELL_COLORS=1
    # 7 is reverse video: the text is the background, which the slots are readable on, as color0 is not
    export LS_COLORS="${{LS_COLORS}}:su=7;31:ow=7;32:st=7;34:"
fi
