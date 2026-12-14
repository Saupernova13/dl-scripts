# Contributing to dl-scripts

Thanks for your interest in improving dl-scripts.

This is a small collection of independent Windows download helpers. Contributions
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

Each tool has a `.cmd` wrapper in the repo root. The wrapper parses arguments and
calls a PowerShell script in a folder of the same name.

The `.cmd` files only handle arguments. All logic lives in the `.ps1` files.
Shared helpers live in `lib/`.

```
<tool>.cmd        ← arg parsing, on PATH; calls the .ps1 with -Named parameters
<tool>/*.ps1      ← the actual logic
lib/*.ps1         ← shared (Initialize-DlConfig; Resolve-MediaPath = drive-registry API client)
```

`dlrom` is split further into modules that `Add-ROM.ps1` loads: `Constants.ps1`,
`Common.ps1`, `Logging.ps1`, `RetroGameTalk.ps1`, `Downloaders.ps1`,
`RomFiles.ps1`, `Clean.ps1` and `SteamRomManager.ps1`.

`Add-ROM.ps1` stays thin. Add a new module for a new concern instead of growing
one file.

`Constants.ps1` loads first. It owns every value that more than one module needs:
job states, downloader ids, ROM and archive extensions, release markers, region
order, and PS Vita build markers.

If you are about to write a second copy of a table or a regex, put it there
instead. Every table in that file began as two or three copies that drifted apart.

`dl tv` is an example of the module layout (`dl movie`, in `Clients/Yts.ps1` and `Tools/Movie/`, `dl game` (a login from `Core/Credentials.ps1`), and `dl anime`, in `Tools/Anime/` over `Clients/Nyaa.ps1`, are smaller ones): `Clients/PirateBay.ps1` and `Clients/KissKH.ps1`
(the KissKH client and every site constant), `Core/Hls.ps1` and `Core/HlsDownload.ps1` (HLS on the
HTTP engine) and `Tools/Tv/` (scoring, filing, matching, the command and the worker). A tool that
hands work to a background worker returns `started` and registers a worker with
`Register-DlCommand`; `lib/Detach.ps1` is only for `dlrom`, which still carries its own spawn code
(moving it over is issue #3).

## Conventions

- **No hardcoded personal paths.** Anything machine-specific goes in one of three
  places: `%LOCALAPPDATA%\dlScripts\config.json`, the drive-registry API at
  runtime, or a parameter. Always ship a sensible default.
- **ASCII only in script content.** No box-drawing characters, smart quotes or
  emoji in `.ps1`, `.cmd` or `.py` files. They break across terminals and editors.
  Plain `# --- Section ---` dividers are fine.
- **Approved PowerShell verbs.** Use `Get-`, `Invoke-`, `Test-`, `Find-`,
  `Format-` and so on. Run `Get-Verb` for the full list. Keep functions small and
  single-purpose.
- **Log through `Write-Log`.** The levels are `INFO`, `SUCCESS`, `WARN`, `ERROR`
  and `DEBUG`. Keep the default output clean. Put step-by-step detail at `DEBUG`,
  which is hidden unless `--verbose` is passed. Use `INFO` only for things the
  user wants to see.
- **Fail soft.** A missing optional dependency, such as Motrix, SRM or a drive,
  should print a clear message and carry on. It must not crash.
- **Commits:** conventional style, e.g. `feat(dlrom): ...`, `fix(dlrom): ...`, `docs: ...`.

## Testing changes

`dlrom` has its own [Pester](https://pester.dev) suite; the `dl` commands are covered by `tests/`. Before opening a PR:

1. Run the tests for the tool you touched, and both when you touch `lib/` (needs Pester 5+:
   `Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser -Force -SkipPublisherCheck`):
   ```powershell
   .\dlrom\tests\Invoke-Tests.ps1          # offline, ~2s - run this every time
   .\dlrom\tests\Invoke-Tests.ps1 -Live    # also hits retrogametalk.com, ~90s
   .\tests\Invoke-Tests.ps1 -Path tests\Tools\Tv        # dl tv, offline
   .\tests\Invoke-Tests.ps1 -Path tests\Clients\KissKH.Tests.ps1   # the KissKH client, offline
   .\tests\Invoke-Tests.ps1 -Live -Path tests\Clients\KissKH.Live.Tests.ps1   # also hits kisskh.co
   .\tests\Invoke-Tests.ps1 -Path tests\Tools\Book       # dl book, offline, ~5s
   .\tests\Invoke-Tests.ps1 -Path tests\Clients\LibGen.Tests.ps1   # the LibGen client, offline
   .\tests\Invoke-Tests.ps1 -Live -Path tests\Clients\LibGen.Live.Tests.ps1   # also hits libgen.la
   .\tests\Invoke-Tests.ps1 -Path tests\Tools\Manga      # dl manga, offline, ~5s (fixtures from weebcentral.com and nyaa.si)
   .\tests\Invoke-Tests.ps1 -Path tests\Clients\Nyaa.Tests.ps1   # the nyaa.si client, offline (WeebCentral.Tests.ps1 and QBittorrent.Tests.ps1 sit beside it)
   .\tests\Invoke-Tests.ps1 -Path tests\Tools\Comics     # dl comics, offline, ~5s (fixtures from getcomics.org)
   .\tests\Invoke-Tests.ps1 -Path tests\Clients\GetComics.Tests.ps1   # the GetComics client, offline
   .\tests\Invoke-Tests.ps1 -Path tests\Tools\Subs       # dl subs, offline (the sync engine runs on synthetic audio)
   .\tests\Invoke-Tests.ps1 -Path tests\Clients\OpenSubtitles.Tests.ps1   # the OpenSubtitles client, offline (YifySubs.Tests.ps1 sits beside it)
   ```
   The KissKH client suite pins the request signing and subtitle decryption with
   known answers, and the tv suite runs matching and episode selection against `tests/fixtures/kisskh/`.
   Run its `Live` suite whenever KissKH downloads start failing.

   The offline suite mocks exactly one thing: `Invoke-WebRequest`. Everything else
   is the real code, run against trimmed captures of real pages in
   `dlrom/tests/fixtures/`. Add cases there when you touch URL building, parsing
   or selection.

   The `Live` suite catches the site changing underneath us. That means a renamed
   category, a filter that stops matching, or a login appearing. Run it before
   shipping anything that touches `RetroGameTalk.ps1`, and whenever `dlrom` starts
   finding nothing.

2. Parse-check every script you touched (the tests only cover `dlrom`):
   ```powershell
   Get-ChildItem .\dlrom\*.ps1, .\lib\*.ps1 | ForEach-Object {
       $e = $null
       [System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$null, [ref]$e) | Out-Null
       if ($e) { "$($_.Name):"; $e }
   }
   ```
3. Run the tool end-to-end against a real query, and once with `--verbose` to confirm the detailed path.
4. For `dlrom`, `--links-only` is a quick way to exercise search + link reveal without downloading.
   For `dl tv`'s KissKH path, `dl tv "<short drama>" --asian --episodes 1` downloads a single episode end to end.

## Scope and legality

These scripts automate downloads from third-party sites. Only use them for content you are legally
entitled to (e.g. backups of games you own). Please don't add features whose primary purpose is to
circumvent paywalls or DRM beyond what the target sites already serve publicly.
