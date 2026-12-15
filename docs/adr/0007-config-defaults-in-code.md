# 0007. Config: defaults in code, the file holds overrides only

Status: Accepted, 2026-12-14

## Context

- `Initialize-DlConfig` rewrote `config.json` on every run to add missing keys. Defaults were frozen
  into the user's file, so a later change to a default never reached an existing install. Running
  dlcomics once wrote the home-folder fallback into the file as the comics destination.
- The qBittorrent address was repeated as `qbitHost` in five sections, defaulting to port 8080,
  while the README said qBittorrent listens on 8075. dlrom alone read the port from qBittorrent's own
  settings, and alone could log in.
- dlrom kept its own config holder, in which a blank value meant "use the default".
- The drive registry URL was read by a second function that swallowed a broken file and silently
  used the default.
- dlgame read a separate `.settings` file.

## Decision

- Each command registers its defaults with `Register-DlCommand -ConfigDefaults`. Shared services have
  one section each: `qbittorrent`, `driveRegistry`, `destinations`, `jobs`.
- `config.json` holds only what the user changes. Loading merges it over the defaults and never
  writes. A file that does not parse is an error that names the file.
- `qbittorrent.url` is blank by default, which means the WebUI port in qBittorrent's own settings,
  then `http://localhost:8080`.
- `dl config` prints the effective config and where each value came from; `dl config --init` writes
  a starter file.

## Consequences

- Changing a default in code reaches every install.
- Key names change, so the existing `config.json` is rewritten once at cutover; no code reads the old
  keys.
