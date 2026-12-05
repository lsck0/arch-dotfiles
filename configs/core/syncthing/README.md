# syncthing

Syncs `~/sync` with the homelab NAS over LAN or wireguard, with 30 days of staggered versioning. The NAS is
`nas.syncthing` in `platforms/homelab.nu`.

The identity comes from `configs/secrets/keys/syncthing/<hostname>/`, which holds `cert.pem`, `key.pem` and
`config.xml`. Without it you get a new device ID to pair at `http://127.0.0.1:8384`. Never share a device ID between
machines. `dot sync` carries `config.xml` back when its devices, addresses or folders changed.

Discovery, relays, NAT and reporting are off. The GUI password comes from `configs/secrets/keys/syncthing/gui-password`,
or is generated into `~/.local/state/syncthing/gui-password`.
