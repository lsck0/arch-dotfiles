# Proton

Each machine needs one sign-in by hand.

1. Run `protonvpn signin`. After that `toggle-route proton` connects.
2. For `pass`, core/gnupg imports the key and the store arrives through syncthing. Run `pass init <gpg-key-id>` only to
   start a brand-new store. TOTP codes live in Proton Authenticator, not in pass.
3. Start Proton Pass, Mail and Authenticator, and Meet if you use it, and sign in.

## Sessions across a reinstall

`sessions` keeps those sign-ins over a reinstall of the same machine. `dot sync` backs up each app's session into
`configs/secrets/keys/proton/<host>/<app>.tar`, which is git-crypt. That is the session files under the app's state dir,
and for Authenticator and the VPN also its Secret Service items. It works per host only. Proton rotates refresh tokens,
so a session copied to a second machine logs the first one out.

- Pass, Mail and Meet keep no key in the keyring. Mail and Meet store cookies in plain text. Pass uses Chromium's fixed
  `basic` key, pinned through `--password-store=basic` in its desktop entry, since plasma would pick kwallet otherwise.
  The repo's git-crypt and the disk's LUKS protect them, like every other file in `~/.config`.
- Authenticator keeps its database key in the login keyring. The VPN, both the cli and the qt app, keeps its whole
  session there. The backup carries those items and the restore re-creates them in the new keyring.
- Restore runs in `link` during the install chain for the keyring-free apps. It runs once more at the first login
  through `proton-sessions-restore.service`, before `graphical-session.target`, once the pam-opened keyring is up. An
  app is restored only while nothing of its session is on the machine, so a newer sign-in is never replaced. It is done
  once every app is settled, which `~/.local/state/proton-sessions/restored` marks.
- The backup is as fresh as the last `dot sync`. Run one right before reinstalling. Don't start the apps on the old
  install afterwards, or a rotated refresh token leaves the restored copy signed out.
