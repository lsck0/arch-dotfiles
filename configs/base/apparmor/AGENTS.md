# base/apparmor

Profiles, drop-ins, denials, the enforce policy and `aa`: `l-dotfiles-apparmor-profile`. Layout only here:

- `config/profiles.conf`: the mode table; `config/profiles/<name>`: own profiles, installed as
  `/etc/apparmor.d/<name>.dotfiles`; `config/modes`: apparmor.d's `/etc/apparmor/modes`; `config/local/`: drop-ins on
  apparmor.d profiles and the `child-open*` openers; `config/abstractions/`: shared fragments (`deny-exec-later` closes
  what shells and tools source or run later; `scheme-handlers` lists the apps a browser or chat link may open by URL
  scheme, never a terminal, shell, agent CLI or editor such as codium or zed, since a web page picks their arguments).
- `mod.nu`: `tunables` defines `@{DOTFILES}`; `OVERRIDES` regenerates apparmor.d profiles whose nested optional-usr
  attachment apparmor 4.1.8 cannot attach.
- `./apparmor.test.nu` (part of lint) parses with `--skip-cache`, so it needs no root.
