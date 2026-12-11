# Steam

Steam runs Millennium with the cyberpunk theme by default. Setting `gaming/steam.millennium` to false unlinks it for
this login and keeps the package. wallust renders `colors.css` into the theme dir, and it applies on the next Steam
start. `steam-bootstrap` links millennium into Steam's runtime once it exists. An apply reruns it while a link is
missing. The user-hook that calls it is dropped by the next apply once `libXtst` is linked.

On the first run, start Steam once, then restart it. If Steam was open during the apply, pick the theme by hand under
Settings, Themes, Client Theme, Cyberpunk.

`steam-launch.nu` starts Steam with OBS capture. It first runs `steam-launch-options.nu`, which fills
`gaming/steam.launch_options` into every installed game whose own are empty or ours. The default is
`ENABLE_VKBASALT=1 gamemoderun mangohud %command%`, and PNGTuber Plus gets its own line. Steam's own tools like Proton
and the runtimes never get it. An apply runs the same fill. vkBasalt comes from `gaming/vkbasalt`.

Gamemode and MangoHud stay per game. Gamemode preloaded into the client breaks the webhelper, and `MANGOHUD=1` on the
client makes its fossilize_replay helper abort at exit. Launch options set by hand are kept.
