# 0008. One destination resolver that checks every drive

Status: Accepted, 2026-12-14

## Context

Eight tools carried their own copy of "flag, then drive registry, then config, then home", and dlrom
had two more.

- The connected-drive check ran only on a `--dest` path. A registry or config path on a missing drive
  was used as is, and the download failed later or landed on a phantom folder.
- Four tools reported a dead drive with `Write-Error`, three with a log line.
- A destination set in config was used only when the registry was down, so setting it appeared to do
  nothing.

## Decision

`Resolve-DlDestination -Media <type> [-Override <path>]` in `Tools/Shared/Destination.ps1` is the only
resolver, over a drive registry client:

1. `--dest`
2. `destinations.<type>` in config
3. the drive registry's `/resolve?media=<type>`
4. `<home>/<Media folder>`, with a warning that the registry was unreachable

Whatever it picks must be on a connected drive, or it throws an error naming the path. The folder is
not created: resolving has no side effect, so `--list` leaves the disk alone, and whatever saves into it (`Add-DlTorrent`, the download helpers, the job workers) creates it. Media types are the registry's names (`tv`, `movie`, `anime_series`,
`anime_movie`, `book`, `manga`, `comic`, `game_pc`, `rom`).

## Consequences

- A config destination now wins over the registry, because a value someone set must take effect.
- No download starts towards a drive that is not there.
