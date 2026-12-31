# 0014. `dl rom --to ps5`: the console downloads itself

Status: Accepted, 2026-12-29

## Context

Getting a game onto a jailbroken PS5 meant downloading it on the computer, copying tens of gigabytes to the
console, installing it by hand and deleting both copies. The console can run Transmission, so the computer does not
need to carry the data.

## Decision

- **The console downloads.** `dl` fetches the bot's `.torrent` and gives it to Transmission on the PS5 over its RPC
  (`Clients/Transmission.ps1`). Nothing else passes through the computer.
- **Who owns what.** PS5Tools owns console operations (install, move, unpack); `dl` owns the search, the job and the
  policy (what a release must hold, where it goes, when it is deleted). PS5Tools is a separate module, imported only
  for `--to ps5`.
- **Refused before the download.** The file list is checked right after the torrent is added paused: a release the
  PS5 cannot use, or that does not fit, is removed again.
- **Verified before installing.** A finished download can be incomplete after a network drop, so it is verified first.
- **Deleted only after the install is confirmed.** The download is removed from the console once the game is
  installed or in place; a failure keeps it for `dl resume`.
- **A torrent the console already had is never touched**, as with qBittorrent.

## Consequences

- A PS5 job's `destination` is a label (`PS5 home screen`, `PS5 switch`), not a folder. Code that handles rom jobs
  asks `Test-RomLocalJob` (the kind's `Local` in `Tools/Rom/RomJob.ps1`) before using it as a path.
- The job needs the console on to progress. While it is off the worker waits.
- There is no Steam step, installed-game check or ROM library for these jobs.
