# The look options: color grading's default preset is warm-contrast (was default), a stored pick follows;
# core/wallust.opacity_boost became desktop/hyprland.glass_opacity, the one glass control, and window_opacity and
# fx_flicker are gone: a custom profile's stored values follow.
use options.nu [options-file-set]
use state.nu [xdg save-atomic]

export def up []: nothing -> nothing {
    let preset = xdg state color-grading preset
    if ($preset | path exists) and (open --raw $preset | str trim) == "default" { "warm-contrast\n" | save-atomic $preset }

    let file = xdg config dotfiles options.nuon
    if not ($file | path exists) { return }
    let boost = open $file | get --optional "core/wallust" | get --optional opacity_boost

    if $boost != null {
        options-file-set $file ["desktop/hyprland" glass_opacity] $boost
        options-file-set $file ["core/wallust" opacity_boost] null --remove
    }
    options-file-set $file ["desktop/hyprland" window_opacity] null --remove
    options-file-set $file ["desktop/quickshell" fx_flicker] null --remove
}
