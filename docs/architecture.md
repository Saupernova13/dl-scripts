# dl-scripts architecture

dl-scripts downloads media from the command line: TV, movies, anime, books, manga, comics, PC games,
console ROMs and subtitles. It is one PowerShell module behind one command, `dl`.

The decisions behind this design, and what each one replaced, are recorded in [`adr/`](adr/README.md).

## Runtime

- **Windows PowerShell 5.1** on Windows and **PowerShell 7** on Linux and the Steam Deck. Code sticks to
  what both run: no PowerShell classes, no `??`, `?.` or ternaries, no `ForEach-Object -Parallel`.
- **The chain is ours.** Every source is implemented here, on .NET. No third-party downloader
  (aria2, Motrix, download managers), no Python. C# appears only where PowerShell is too slow: the
  subtitle audio aligner and the Telegram MTProto crypto. Both compile on first use
  ([ADR 0010](adr/0010-powershell-and-dotnet-only.md)).

## Layout

```
dl.ps1                    entry point: imports the module, runs Invoke-DlCli, sets the exit code
dl.cmd                    Windows shim on PATH
bin/dl                    Linux shim on PATH
src/DlScripts/
  DlScripts.psd1          module manifest
  DlScripts.psm1          loads Core, Clients, Tools, Cli in that order; exports Invoke-DlCli only
  Core/                   talks to no external service and knows no tool
  Clients/                one file (or folder) per external service
  Tools/                  one file (or folder) per command
    Shared/               helpers several commands use (destination choice, torrent hand-off, finding a download to pause or remove)
    Builtin/              jobs, status, pause, resume, remove, worker, config, credential, clean
  Cli/                    argument parsing, help, dispatch, rendering
  Native/                 C# sources compiled on first use
tests/
  Invoke-Tests.ps1        the one test runner
  Invoke-Lint.ps1         PSScriptAnalyzer with PSScriptAnalyzerSettings.psd1
  TestHelpers.psm1        fixtures, fake HTTP, temp data roots, CLI capture
  FakeHttpHandler.cs      the fake HTTP handler (test helpers compile it)
  Architecture.Tests.ps1  enforces the dependency rule
  Core/ Clients/ Tools/ Cli/   mirror src
  fixtures/<area>/
docs/
  architecture.md         this file
  job-store.md            the job file contract (read by the sys-mon watchdog)
  sources/               upkeep notes per source site (sources/kisskh.md)
  tools/                  per-tool behaviour specs (tools/rom.md)
  adr/                    decision records
```

## Layers and the dependency rule

```
Cli  ->  Tools  ->  Clients  ->  Core
```

A file calls functions from its own layer or a layer to its right, never to its left.

| Layer | Knows about | Never touches |
|---|---|---|
| **Core** | files, processes, HTTP, JSON, text, config, jobs | any external service, any command |
| **Clients** | one service's URLs, HTML, JSON and quirks | config, jobs, destinations, other services |
| **Tools** | which clients to call, ranking, folders, job payloads | URLs, HTML, raw HTTP |
| **Cli** | arguments, help, rendering, exit codes | business logic |

External services include the user's own: qBittorrent and the drive registry are clients like any
website. Clients take what they need (a base URL, a credential) as parameters.

`tests/Architecture.Tests.ps1` parses every file and fails when a function calls one defined in a
layer to its left, or when a client calls config, job or destination functions.

## Core components

| Component | File | Responsibility |
|---|---|---|
| Log | `Core/Log.ps1` | `Write-DlLog`, the progress line, the job log sink. Everything goes to stderr |
| Platform | `Core/Platform.ps1` | OS checks, config root, data root, home folders |
| File | `Core/File.ps1` | UTF-8 without BOM reads and writes, folder creation |
| Config | `Core/Config.ps1` | Merges defaults that tools register with the user's file. Never writes on load |
| Credentials | `Core/Credentials.ps1` | Per-user secret store (DPAPI on Windows, a 0600 file on Linux) |
| Text | `Core/Text.ps1` | Match keys, safe file and folder names, size, speed and duration formatting, size parsing |
| Archive | `Core/Archive.ps1` | An archive's type by signature, the volumes of a split archive, unpacking (7-Zip, unrar for a rar where it is on PATH, or the built-in reader for a zip; a zip entry never lands outside the destination), and a zip writer that goes through a `.part` file |
| Http | `Core/Http.ps1` | Sessions, text and JSON requests, redirects, retries |
| HttpDownload | `Core/HttpDownload.ps1` | Resumable streamed downloads on the HTTP engine |
| HttpLength | `Core/HttpLength.ps1` | The length of a remote file without downloading it (HEAD, then a one-byte Range) |
| HttpFileInfo | `Core/HttpFileInfo.ps1` | The name, size and type of the file a link leads to, from one GET that stops at the headers |
| Hls | `Core/Hls.ps1`, `Core/HlsDownload.ps1` | HLS as a protocol: master and media playlists, byte ranges, AES-128 segments, saving a stream through a `.part` file on the HTTP engine, the ffmpeg remux to `.mp4` |
| Process | `Core/Process.ps1` | Finding native tools (ffmpeg, 7-Zip), running them, starting detached workers, stopping a process tree after checking its command line |
| JobStore | `Core/JobStore.ps1` | Job files: paths, read, atomic save, create, list, orphan detection, retention, log tail |
| JobRunner | `Core/JobRunner.ps1` | Progress, speed and ETA, completion, starting and running a worker, and pausing, resuming and removing a job |
| Results | `Core/Results.ps1` | Result objects and their status vocabulary |
| Registry | `Core/Registry.ps1` | `Register-DlCommand`, `Register-DlConfigDefaults` and `Register-DlCleaner`: how commands, workers, config defaults and what `dl clean` may remove plug in |
| Bencode | `Core/Bencode.ps1` | Decoding `.torrent` files |

Destination choice is not Core, because it asks the drive registry: it is
`Tools/Shared/Destination.ps1`, over `Clients/DriveRegistry.ps1`.

## Clients

| Client | File | Service |
|---|---|---|
| Appnetica | `Clients/Appnetica.ps1` | appnetica.com login (the pb_auth cookie), search data, a game page's .torrent link and the .torrent bytes; takes the email and password as parameters |
| DriveRegistry | `Clients/DriveRegistry.ps1` | The user's drive registry: which folder a media type goes to |
| GetComics | `Clients/GetComics.ps1` | getcomics.org search, post pages and download links |
| KissKH | `Clients/KissKH.ps1`, `Clients/KissKHSubtitle.ps1` | kisskh search, dramas and episodes, the signed stream request (the request-signing constants are the block at the top), subtitle tracks and their decryption. Upkeep: [`sources/kisskh.md`](sources/kisskh.md) |
| LibGen | `Clients/LibGen.ps1` | Library Genesis search and download pages |
| OpenSubtitles | `Clients/OpenSubtitles.ps1`, `Clients/OpenSubtitlesRank.ps1` | The open REST search at rest.opensubtitles.org (by file hash and IMDb id), ranking of the rows, and the gzipped download; the base URL is a parameter (`subs.openSubtitlesUrl`) |
| NswtlBot | `Clients/NswtlBot.ps1`, `Clients/TelegramBot.ps1` | The NSWTL Telegram library bots: which bot serves which console, how their replies are parsed (several layouts) and the conversation (search, pages, `/download`), over the Telegram client |
| PS5 | `Clients/PS5.ps1` | A jailbroken PS5: which of its addresses answers, and the console operations of the PS5Tools module (install a .pkg, move, unpack .nsz, item type, new folder), with their host output silenced |
| Transmission | `Clients/Transmission.ps1` | Transmission's RPC (on the PS5): the session id, adding a .torrent, reading, stopping, starting, verifying, renaming and removing a torrent, free space; takes the base URL as a parameter |
| PirateBay | `Clients/PirateBay.ps1` | apibay.org TV search rows and the magnet link for a torrent |
| YifySubs | `Clients/YifySubs.ps1` | yts-subs.com subtitle lists by IMDb id and the zipped subtitle download; the two addresses are parameters (`subs.yifyUrl`, `subs.yifyDownloadUrl`) |
| Yts | `Clients/Yts.ps1` | YTS list_movies search: movies with their IMDb id, plot, torrents and a magnet link for each; the base URL is a parameter (`movie.ytsBaseUrl`) |
| PixelDrain | `Clients/PixelDrain.ps1` | pixeldrain.com file info and download URLs |
| Nyaa | `Clients/Nyaa.ps1` | nyaa.si search rows and file lists, by category, sort and trust filter (shared by the manga and anime tools) |
| WeebCentral | `Clients/WeebCentral.ps1` | weebcentral.com search, series pages, chapter lists and page images |
| RetroGameTalk | `Clients/RetroGameTalk.ps1` | The Repo at retrogametalk.com: platform categories, search results, a game page's download links (the WordPress nonce and cookie jar included) |
| Telegram | `Clients/Telegram/` | A native MTProto user-account client on .NET alone: TL schema and codec, crypto (`TgNative.cs`), handshake, transport, login, session file, messages and downloads. Takes the API id and hash as parameters |
| QBittorrent | `Clients/QBittorrent.ps1` | The user's qBittorrent Web API: adding a torrent (a link, or a .torrent file uploaded as multipart), listing torrents and files, selecting files, starting, stopping and removing, and finding the Web UI port. Tools reach it through `Tools/Shared/Torrent.ps1` (`Add-DlTorrent`), which owns the `qbittorrent.url` config |

## How a command plugs in

Every command file ends with its registrations:

```powershell
Register-DlConfigDefaults -Section 'comics' -Values @{ minSeeds = 0 }
Register-DlCommand -Name 'comics' -Function 'Invoke-DlComics' -Summary 'Western comics from GetComics' `
    -Worker 'Invoke-DlComicsJob' -Control 'Invoke-DlComicsControl'
```

`-Hidden` keeps a command out of `dl help` (`worker` is hidden). `-Control` names the function `dl pause`
and `dl remove` call for the tool's jobs (see Jobs below).

The CLI builds its command list, help and flags from the registry, and the job runner finds a job's
worker there. Adding a tool means adding its file; no other file changes (open/closed).

## The command surface

```
dl <tool> <query> [--flags]     tv, movie, anime, book, manga, comics, game, rom, subs
dl <link>                       the same as dl link <link>: download the file a link leads to
dl telegram login|status|logout the Telegram account behind dl rom
dl steam-sync                   add queued and new ROMs to Steam (Steam ROM Manager)
dl clean [--list] [--all]       remove what tools leave behind (each tool registers a cleaner)
dl jobs                         every background job, newest first
dl status <jobId>               one job
dl pause <id or name>           stop a download without losing what it has (a job or a torrent)
dl resume <id or name>          continue a paused, failed or orphaned download; starts the worker detached
                                and returns at once (the watchdog uses this with a job id)
dl remove <id or name> [--files]
                                stop a download and delete its unfinished files; finished files stay
dl config [--init]              show the effective config, or write a starter file
dl credential set <name>        store a login or API key
dl help [command]
```

Flags are derived from the command function's parameters ([ADR 0003](adr/0003-one-dl-command.md)):
`-MaxResults` is `--max-results`, a `[switch]` is a bare flag, anything else takes a value,
`Position = 0` is
the positional argument, `[Alias()]` adds names, `[ValidateSet()]` lists the choices, and
comment-based help supplies the text. Every command also takes `--json`, `--verbose` and `--quiet`.

## Output contract

stdout carries the result and nothing else. stderr carries logs and progress
([ADR 0004](adr/0004-results-on-stdout-logs-on-stderr.md)).

| `status` | Meaning | Extra fields | Exit code |
|---|---|---|---|
| `saved` | files are on disk | `paths` | 0 |
| `queued` | handed to qBittorrent | `torrent`, `destination` | 0 |
| `started` | a background job is running | `jobId`, `destination` | 0 |
| `listed` | `--list`: nothing downloaded ([ADR 0012](adr/0012-list-then-pick.md)) | `items` | 0 |
| `upToDate` | nothing new to fetch | `destination` | 0 |
| `paused` | `dl pause`: the download is stopped | `jobId` or `torrentId`, `destination` | 0 |
| `removed` | `dl remove`: the download is gone | `jobId` or `torrentId`, `destination` | 0 |
| `notFound` | no match | | 2 |
| `failed` | an error stopped the command | `error` | 1 |

Bad arguments exit 3 with usage on stderr. Every result also has `tool`, `title` and `message`.
With `--json` the result is one JSON document on one line; otherwise it is a short human summary.

## Jobs

Long downloads run as detached workers. All tools share one store, `<data root>/jobs/<id>.json` with
`<id>.log` beside it; the schema is the contract in [`job-store.md`](job-store.md)
([ADR 0005](adr/0005-one-job-store.md)).

- Only the worker writes a job after it is created, and every write is atomic (temp file, then
  replace). Readers never write: `orphaned` is derived from a dead `pid` when a job is read.
- Every job is resumable. `dl resume <id>` starts a detached `dl worker <id>`, which runs the tool's worker; the
  worker skips finished work. `resume` returns at once with `started`.
- `dl pause` stops the worker process (checking first that its command line holds the job id, so a shell or a
  reused pid is never killed) and stores the job as `paused`. `dl remove` stops it, deletes the tool's unfinished
  pieces and then the job files. Each tool registers a `-Control` function for its own pieces
  ([ADR 0013](adr/0013-pause-and-remove.md)).
- Pause, resume and remove also work on torrents in qBittorrent, with or without a job (`Tools/Shared/Download.ps1`).
- Finished jobs older than `jobs.keepDays` are deleted when a new job starts.
- A worker's output is discarded; its log is `<id>.log`, written by the worker itself. A job no worker has
  claimed (`pending`, pid 0) is orphaned once it was last saved more than 120 seconds ago: the spawn was lost.

## Config

One file, `<config root>/config.json`, holding only what the user overrides
([ADR 0007](adr/0007-config-defaults-in-code.md)). Defaults live in code beside the tool that owns them.
Shared services have one section each (`qbittorrent`, `driveRegistry`, `destinations`, `jobs`); a
tool's own knobs sit under its name. Secrets are never in this file
([ADR 0009](adr/0009-credential-store.md)).

| Root | Windows | Linux |
|---|---|---|
| config | `%LOCALAPPDATA%\dlScripts` | `$XDG_CONFIG_HOME/dlScripts` or `~/.config/dlScripts` |
| data (jobs, sessions, caches) | `%LOCALAPPDATA%\dlScripts` | `$XDG_DATA_HOME/dlScripts` or `~/.local/share/dlScripts` |

The environment variables `DL_CONFIG_HOME` and `DL_DATA_HOME` replace the config and data roots on
any platform. They win over everything else; tests and portable installs use them.

## Destinations

`Resolve-DlDestination -Media <type>` in `Tools/Shared/Destination.ps1` picks, in order: `--dest`,
`destinations.<type>` in config, the drive registry's `/resolve?media=<type>`, then a folder under
home with a warning. Whatever it picks must be on a connected drive and is created if missing
([ADR 0008](adr/0008-destination-resolution.md)).
Media types are the drive registry's: `tv`, `movie`, `anime_series`, `anime_movie`, `book`, `manga`,
`comic`, `game_pc`, `rom`. `download` (`dl link`) is not one of them: it goes to the home `Downloads` folder
and never asks the registry.

## HTTP

One engine on `System.Net.Http.HttpClient` ([ADR 0006](adr/0006-one-http-engine.md)). One User-Agent,
TLS 1.2+ set once at import, retries with exponential backoff on network errors, 429 and 5xx
(honouring `Retry-After`), a stall timeout on streamed reads, and resumable downloads that write
`<file>.part` and rename only after the length checks out.

## Errors

- Library code throws. It never calls `exit`, never prints a result, never swallows an error.
- A `catch` either handles the error, and logs at DEBUG what it ignored and why, or rethrows.
- `Invoke-DlCli` is the only place an exception becomes a `failed` result and an exit code.
- The module runs with `$ErrorActionPreference = 'Stop'`.

## Conventions

- **Names**: approved verbs. Core functions carry a `Dl` noun prefix (`Get-DlConfig`); client
  functions are named for their service (`Find-NyaaTorrent`); command functions are
  `Invoke-Dl<Command>` and workers `Invoke-Dl<Command>Job`.
- **Size**: a file does one job and stays under about 300 lines; a function does one thing and stays
  under about 40. Longer needs a reason a reviewer accepts.
- **State**: constants are UPPER_SNAKE `$script:` values at the top of the file that owns them.
  Mutable module state is limited to caches, each named in its file's header.
- **Data**: functions return `[pscustomobject]` with a `PSTypeName`; no PowerShell classes.
- **Text files**: ASCII. CRLF for `.ps1`, `.psd1`, `.psm1` and `.cmd`; LF for `bin/*` and `.sh`.
- **Tests**: offline by default, live suites tagged `Live`. Run only the area you changed, one run at
  a time ([ADR 0011](adr/0011-tests-and-lint.md)).
