# 0002. One PowerShell module in four layers

Status: Accepted, 2026-12-14

## Context

Each tool was a folder of scripts dot-sourced into one shared scope, plus a `lib/` folder. Copying a
tool to start the next one was the main way code was reused. Measured on 2026-12-14:

| Concern | Copies |
|---|---|
| `Write-Log` | 7, with three different behaviours for DEBUG lines |
| Job store | 4. The tv, manga and comics stores share 168 to 200 of their ~230 lines, renamed |
| Destination choice (flag, registry, config, home) | 8, with two error styles |
| qBittorrent "add torrent" | 6, two of them hand-built multipart uploads |
| nyaa.si search and parse | 2, diverged in URL, decoding, row rules and scoring |
| Title match keys | 6 variants |
| File and folder name sanitisers | 7 variants that disagree on what to strip or replace |
| Size, speed and duration formatting | 8 functions with different output |
| Page-fetch wrappers | 8, with 6 User-Agents and TLS 1.2 forced in only 2 tools |

Entry scripts ran 55 to 370 lines of top-level code mixing argument handling, config, network calls
and file writes. Because dot-sourcing shares a scope, `$script:` variables set in one file steered
code in another (dlrom's logging flags, downloader choice and config holder).

## Decision

One module, `src/DlScripts`, in four layers: **Core** (no website, no tool), **Clients** (one per
external service), **Tools** (one per command, orchestrating clients) and **Cli**. A file may call
only its own layer or the layers below it. `tests/Architecture.Tests.ps1` enforces that by parsing
every file.

Commands plug in through `Register-DlCommand` (name, function, worker, config defaults), so adding a
tool changes no shared file. The module exports only `Invoke-DlCli`; everything else is private to
the module's scope.

The old per-tool folders and `lib/` are deleted as each tool moves. Nothing in the module wraps or
calls them.

## Consequences

- Each concern exists once and is tested once.
- Module scope ends cross-file `$script:` steering; state that must exist is a named cache.
- Every command loads the whole module. The native C# parts compile lazily so they do not add to it.
- Tests reach private functions through `InModuleScope`.
