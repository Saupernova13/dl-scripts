# 0010. PowerShell and .NET only; C# for hot paths

Status: Accepted, 2026-12-14

## Context

- `dlrom/ps2_torrent.py` existed only to read `.torrent` files, which made Python a runtime
  dependency of dlrom.
- `dlsubs/SubSync.cs` aligns subtitles by cross-correlating audio, millions of samples per film.
  It was compiled with `Add-Type` every time dlsubs ran.
- The Telegram client's crypto (AES-IGE, RSA, Diffie-Hellman) was C# in a PowerShell here-string,
  also compiled on every load.

## Decision

- `.torrent` files are read by `Core/Bencode.ps1`, a PowerShell bencode decoder. `ps2_torrent.py` is
  deleted.
- C# is used only where PowerShell is measurably too slow. The two sources move to
  `src/DlScripts/Native/` as `.cs` files and compile on first use, once per process, so commands
  that do not need them do not pay for the compile.

## Consequences

- PowerShell and .NET are the only runtimes: no Python.
- The C# sources are plain files that an editor and a linter can read.
