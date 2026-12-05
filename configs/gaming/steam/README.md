# Steam

Steam runs Millennium with the cyberpunk theme. wallust renders `colors.css` into the theme dir, and it applies on the
next Steam start. `steam-bootstrap` links millennium into Steam's runtime once it exists. An apply reruns it while a
link is missing. The user-hook that calls it is dropped by the next apply once `libXtst` is linked.

On the first run, start Steam once, then restart it. If Steam was open during the apply, pick the theme by hand under
Settings, Themes, Client Theme, Cyberpunk.

`steam-launch.nu` starts Steam with OBS capture. It first runs `steam-launch-options.nu`, which sets
`ENABLE_VKBASALT=1 gamemoderun mangohud %command%` on newly installed games, never on Steam's own tools like Proton and
the runtimes. vkBasalt comes from `gaming/vkbasalt`.

Gamemode and MangoHud stay per game. Gamemode preloaded into the client breaks the webhelper, and `MANGOHUD=1` on the
client makes its fossilize_replay helper abort at exit. Launch options set by hand are kept.
