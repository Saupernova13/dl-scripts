# Contributing to dl-scripts

Thanks for your interest in improving dl-scripts.

This is a small collection of download helpers behind one `dl` command, for Windows, Linux and the Steam Deck. Contributions
are kept lightweight.

## Where new code goes

New work goes in the `DlScripts` module (`src/DlScripts/`); see `docs/architecture.md`
for the layers and the dependency rule. In short:

- **Core**: shared plumbing with no knowledge of any site or tool (HTTP, files, jobs, config).
- **Clients**: one file per site or service. They fetch and parse; they never read config,
  touch jobs or pick destinations.
- **Tools**: one file per command, ending with `Register-DlCommand`. Adding a tool means
  adding its file only. `Tools/Shared` holds helpers several tools use.
- **Cli**: argument parsing, help and rendering. Nothing else calls it.

A file may only call the layers before it. `tests/Architecture.Tests.ps1` enforces this, and
that source files are ASCII with CRLF line endings.

Run one test file at a time, never the whole suite on a busy machine:

```
powershell -NoProfile -File tests/Invoke-Tests.ps1 -Path tests/Core/Http.Tests.ps1
powershell -NoProfile -File tests/Invoke-Lint.ps1
```

## Repo shape

Every tool is a `dl` command in the `DlScripts` module: `dl.cmd` (Windows) and `bin/dl` (Linux) only start
PowerShell. There is no per-tool wrapper, no `lib/` and no tool folder at the repo root.

```
src/DlScripts/Core/      shared plumbing
src/DlScripts/Clients/   one file (or folder) per external service
src/DlScripts/Tools/     one folder per command (Tools/Rom/ is the biggest)
src/DlScripts/Cli/       arguments, help, rendering
tests/                   mirrors src/; fixtures in tests/fixtures/<area>/
docs/tools/              behaviour specs of the larger tools
```

Keep files near 300 lines: when a tool grows, give a new concern its own file instead of growing
one (`Tools/Rom/` splits platforms, tables, selection, files, install rules, qBittorrent waiting, Steam,
the Deck, the command, the stages and the worker). A table or a regex that two files need lives once, in
the file that owns the concept (`Tools/Rom/RomTables.ps1`, `RomPlatforms.ps1`).

`dl tv` is an example of the module layout (`dl movie`, in `Clients/Yts.ps1` and `Tools/Movie/`, `dl game` (a login from `Core/Credentials.ps1`), and `dl anime`, in `Tools/Anime/` over `Clients/Nyaa.ps1`, are smaller ones): `Clients/PirateBay.ps1` and `Clients/KissKH.ps1`
(the KissKH client and every site constant), `Core/Hls.ps1` and `Core/HlsDownload.ps1` (HLS on the
HTTP engine) and `Tools/Tv/` (scoring, filing, matching, the command and the worker). A tool that
hands work to a background worker returns `started` and registers a worker with
`Register-DlCommand -Worker`. A tool that leaves things behind registers a cleaner with
`Register-DlCleaner` so `dl clean` can remove them.
## Conventions

- **No hardcoded personal paths.** Anything machine-specific goes in one of three
  places: `%LOCALAPPDATA%\dlScripts\config.json`, the drive-registry API at
  runtime, or a parameter. Always ship a sensible default.
- **ASCII only in script content.** No box-drawing characters, smart quotes or
  emoji in `.ps1`, `.psm1`, `.psd1`, `.cs` or `.cmd` files. They break across terminals and editors.
  Plain `# --- Section ---` dividers are fine.
- **Approved PowerShell verbs.** Use `Get-`, `Invoke-`, `Test-`, `Find-`,
  `Format-` and so on. Run `Get-Verb` for the full list. Keep functions small and
  single-purpose.
- **Log through `Write-DlLog`.** The levels are `INFO`, `SUCCESS`, `WARN`, `ERROR`
  and `DEBUG`. Keep the default output clean. Put step-by-step detail at `DEBUG`,
  which is hidden unless `--verbose` is passed. Use `INFO` only for things the
  user wants to see.
- **Fail soft.** A missing optional dependency, such as Steam ROM Manager or a drive,
  should print a clear message and carry on. It must not crash.
- **Commits:** conventional style, e.g. `feat(rom): ...`, `fix(rom): ...`, `docs: ...`.

## Testing changes

Tests are [Pester](https://pester.dev) 5+ suites under `tests/`, mirroring `src/`. Run only the tests for
the code you changed, one file at a time:

```powershell
.\tests\Invoke-Tests.ps1 -Path tests\Tools\Rom\RomSelect.Tests.ps1   # dl rom: selection, offline
.\tests\Invoke-Tests.ps1 -Path tests\Tools\Rom\RomWorker.Tests.ps1   # dl rom: the job worker
.\tests\Invoke-Tests.ps1 -Path tests\Clients\Telegram.Tests.ps1      # the Telegram client (known-answer vectors)
.\tests\Invoke-Tests.ps1 -Path tests\Clients\RetroGameTalk.Tests.ps1 # The Repo client, from fixtures
.\tests\Invoke-Tests.ps1 -Path tests\Tools\Tv                        # dl tv, offline
.\tests\Invoke-Tests.ps1 -Live -Path tests\Clients\KissKH.Live.Tests.ps1   # also hits kisskh.co
.\tests\Invoke-Tests.ps1 -Path tests\Architecture.Tests.ps1          # layers, ASCII, CRLF, top-level statements
```

A test runs the real code, against temp folders. It may mock only what `tests/EdgeFunctions.psd1` lists
and commands from outside the module; `tests/Architecture.Tests.ps1` enforces this. HTTP goes through
`Use-DlFakeHttp` (trimmed captures of real pages are in `tests/fixtures/`). The network, detached
processes and Telegram are blocked in tests unless faked. Destinations must point into the test root.

Add cases when you touch URL building, parsing or selection. The `Live` suites catch a site changing underneath us (a renamed category,
a filter that stops matching, a login appearing); run one whenever its tool starts finding nothing.

Before opening a PR:

1. Run the tests for the area you touched plus `Architecture.Tests.ps1`, and `tests/Invoke-Lint.ps1`.
2. Run the command end to end against a real query with `--list`, and once with `--verbose` to see the
   detailed path. `dl rom "<title>" --platform <console> --list` exercises search and selection without
   downloading; `dl tv "<short drama>" --asian --episodes 1` downloads a single episode end to end.
## Scope and legality

These scripts automate downloads from third-party sites. Only use them for content you are legally
entitled to (e.g. backups of games you own). Please don't add features whose primary purpose is to
circumvent paywalls or DRM beyond what the target sites already serve publicly.
