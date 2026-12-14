# dl-scripts

Nine PowerShell scripts that search for media, download it, and put it where it
belongs.

Runs on **Windows and Linux**, including the **Steam Deck**.

| Script | Downloads | From | Using |
|--------|-----------|------|-------|
| `dl anime` ([architecture](docs/architecture.md)) | Anime series and films | nyaa.si | qBittorrent |
| `dl book` ([architecture](docs/architecture.md)) | Books, novels and textbooks | Library Genesis | direct download (resumable), in the foreground |
| `dl comics` ([architecture](docs/architecture.md)) | Western comic books | GetComics | direct download (resumable) in a background job |
| `dl game` ([architecture](docs/architecture.md)) | PC games | appnetica.com | qBittorrent |
| `dl manga` ([architecture](docs/architecture.md)) | Manga, manhwa and manhua | nyaa.si (volumes), Weeb Central (chapters) | qBittorrent, or in-memory download into .cbz files in a background job |
| `dl movie` ([architecture](docs/architecture.md)) | Movies | YTS | qBittorrent |
| `dl subs` ([architecture](docs/architecture.md)) | Subtitles for films that have none, synced to the audio | OpenSubtitles, YIFY Subtitles | ffmpeg |
| `dl tv` ([architecture](docs/architecture.md)) | TV shows, incl. Asian drama | The Pirate Bay, KissKH ([upkeep](docs/sources/kisskh.md)) | qBittorrent, or direct download (resumable, HLS) in a background job |
| [dlrom](dlrom/) | Console ROMs | retrogametalk.com/repo, NSWTL Telegram bots | Motrix, AB, aria2c, curl, BITS, or PowerShell; qBittorrent for Telegram torrents |

`dlrom` does more than download. It unpacks the ROM, installs it into the right
emulator folder, and adds it to Steam.

## Setup

### Windows

Requires Windows PowerShell 5.1 (built in) or PowerShell 7.

1. Add this repo's root folder to `PATH`.
2. Run any script from any terminal - `dl` and `dlrom` resolve to the
   `.cmd` wrappers.

### Linux and Steam Deck

Requires **PowerShell 7**. On an immutable OS like SteamOS there is nothing to install
system-wide - extract the tarball into your home directory:

```sh
mkdir -p ~/.local/pwsh
curl -sL https://github.com/PowerShell/PowerShell/releases/latest/download/powershell-linux-x64.tar.gz \
  | tar zx -C ~/.local/pwsh
```

Then add this repo's **`bin/`** folder to `PATH` (not the root - the root holds
a directory named `dlrom`, which would shadow its launcher):

```sh
export PATH="$PATH:/path/to/dl-scripts/bin"
```

Paths follow each platform's conventions with no configuration: `%LOCALAPPDATA%\dlScripts`
on Windows, `~/.config/dlScripts` and `~/.local/share/dlScripts` on Linux. On a Steam Deck,
`dlrom` reads EmuDeck's own `settings.sh`, so ROMs land wherever EmuDeck was pointed -
usually the SD card - without you configuring anything.

### Steam Deck: Game Mode

Downloads work normally in Game Mode. The **Steam ROM Manager step does not** - in Game
Mode Steam *is* the session, so it cannot be shut down, and SRM would add the shortcut but
silently drop its categories.

So `dlrom` queues that step instead of running it, and applies it when you next enter
Desktop Mode:

```sh
dlrom --steam-queue      # what is waiting
dlrom --sync-steam       # apply it now (refuses while Game Mode is active)

bin/dlrom-install-autostart   # apply it automatically on Desktop Mode login
```

```
dl anime Frieren
dl anime "Your Name" --movie
dl book "Gods and Generals Shaara"
dl comics "Watchmen"
dl comics "Batman Hush" --all
dl game "Spider-Man"
dl manga "Berserk"
dl manga "Omniscient Reader" --from 300
dl movie "Inception"
dl subs "D:\Movies"
dl subs "D:\Movies\Inception (2010)" --check
dl tv "Breaking Bad"
dl tv "Queen of Tears" --asian --episodes 1-4
dlrom "Zelda" --platform n64
dlrom "Danganronpa V3" --platform vita
dlrom "Mario Kart 8" --platform switch      # Telegram bot only
```

Config is created for you at `%LOCALAPPDATA%\dlScripts\config.json` on first run.
There is no manual setup step.

Each subfolder has its own `README.md` with the full options list.

## The main rule: nothing waits for a download

Every script returns as soon as the download is handed off. None of them sit and
wait for gigabytes to arrive.

This matters when the caller is a script, a scheduled task, or an AI agent.

| Script | Returns when | Check progress with |
|--------|--------------|---------------------|
| `dl anime`, `dl game`, `dl movie` | the torrent is queued in qBittorrent | qBittorrent's web page on `:8075` |
| `dl tv` from KissKH | a worker has started (a `started` result with the job id), or the result is `upToDate` | `dl status <jobId>` or `dl jobs` |
| `dl manga` as torrent | the volume torrent is queued in qBittorrent (a `queued` result) | qBittorrent's web page |
| `dl manga` as chapters | a worker has started (a `started` result with the job id), or the result is `upToDate` | `dl status <jobId>` or `dl jobs` |
| `dl comics` | a worker has started (a `started` result with the job id) | `dl status <jobId>` or `dl jobs` |
| `dl book` | the book is downloaded, checked and filed (a `saved` result, or `upToDate` when it is already in the library; books are small, so it runs in the foreground) | the result: `dl book "..." --json` |
| `dl subs` | every film under the path is checked and its subtitles written (a few seconds to minutes per film, in the foreground; one result with an item per film) | the result: `dl subs "D:\Movies" --json` |
| `dlrom` | the links are found and a worker has started | `dlrom --status <jobId>` or `dlrom --jobs` |

`dl tv` and `dl anime` file torrent episodes into `<Show>\Season NN` (anime: `<Show>`), reusing an existing show folder. `dl tv` files KissKH episodes as `<Title>\<Title> S01E<NN>.mp4` with `.<lang>.srt` beside them.

The torrent scripts hand the file to qBittorrent. qBittorrent owns the download
and is where you watch it. They need no job system of their own.

`dlrom`, `dl tv` when it uses KissKH, `dl manga` when it downloads chapters, and `dl comics`, download over HTTP themselves. So they run
a background worker and track it as a job:

```
$ dlrom "Gran Turismo 4" --platform ps2
  Job ID:   a3f9c21b8e04
  Check:    dlrom --status a3f9c21b8e04
$                                          # returns here; the worker keeps going

$ dlrom --status a3f9c21b8e04
  Status:     running
  Step:       downloading
  Progress:   [########............] 41%
```

Use `--wait` on `dlrom` only when you want to sit and watch a progress bar.

**No script prompts you unless you ask.** Use `--interactive` to pick from a list.
Without it, they choose the best match and continue. A run with no console
attached never stops to ask a question. It fails with an explanation instead.

## Seeing what is available, without downloading

`--dry-run` means the same thing everywhere: run the search, show what was found and
what would be taken, then stop. Nothing is queued, spawned or written.

```
dl anime Frieren --list
dl game "Spider-Man" --list
dl subs "D:\Movies" --list
dlrom "Crash Bandicoot" --platform ps1 --dry-run
```

`dl anime Frieren --list` shows the numbered torrents (score, tags, where each would be filed) and `--pick <n>` queues one; it has no `--dry-run`. `dl book` has no `--dry-run`: `dl book "Gods and Generals Shaara" --list` shows the numbered candidates and where each would be filed, and `--pick <n>` downloads one of them. It never prompts. `dl movie "Inception" --list` works the same way (one numbered line per movie, the default marked), with `--quality` choosing the preferred resolution.

`dl subs "D:\Movies" --list` shows per film what it would download or retime and writes nothing; it has no `--dry-run` either.

`--list` is accepted as a synonym, so neither word can start a download by accident.
Two places where it is worth knowing the difference:

- `dl manga --list` shows the numbered options from both sources (the Weeb Central chapters first, then the nyaa.si torrents) and downloads nothing; `--pick <n>` downloads one. It has no `--dry-run`.
- `dl comics --list` shows the ranked GetComics matches (with `--all`, the posts it would fetch) and downloads nothing; `--pick <n>` downloads match `n`. It has no `--dry-run`.
- `dlrom --list` with no game name is the job history, the same as `--jobs`. Give it a
  game name and it previews that search like everywhere else.

A mistyped flag is rejected rather than ignored. `dlrom "Game" --dry-runn` used to slip
through and start a real multi-GB download; now it stops and tells you the option is
not recognised.

### Flags

Kebab-case is the documented style across every command:

| Flag | Effect |
|---|---|
| `--dry-run`, `--list` | Search and report; download nothing |
| `--interactive` | Pick from the results instead of auto-selecting |
| `--dest PATH` | Override the destination |
| `--max-results N` | Cap how many results are considered |
| `--quality Q` | Preferred resolution, `dl movie` only (default `1080p`; `720p`, `2160p`/`4k`, `3D`) |
| `--list`, `--pick N` | `dl tv`, `dl manga`, `dl comics`, `dl book`, `dl movie`, `dl anime`, `dl game`: list the numbered candidates, then download one (no `--dry-run`) |
| `--movie` | `dl anime` only: a film, saved loose in the anime movie root (the default is a series) |
| `--trusted-only`, `--filter TEXT` | `dl anime` only: trusted nyaa uploaders only; extra search words (replaces the automatic "dual audio") |
| `--episodes RANGE` | `dl tv` with KissKH only: `3`, `1-4`, `5-` |
| `--status ID`, `--jobs` | Inspect background jobs (`dlrom`; for `dl tv`, `dl comics` and `dl manga` use `dl status ID` and `dl jobs`) |
| `--chapters`, `--volumes` | `dl manga` only: force Weeb Central chapters or nyaa.si volume torrents |
| `--from N`, `--to N` | `dl manga` only: chapter range (implies `--chapters`) |
| `--shelf manga\|manhwa\|webtoons` | `dl manga` only: override the shelf picked from the Weeb Central type |
| `--all` | `dl comics` only: every post of the matched series, oldest first, not just the best one |
| `--resume ID\|all` | `dlrom` only: restart a Telegram job that stalled, timed out or lost its worker |
| `--check`, `--force` | `dl subs` only: also verify and retime the subtitle files already there; fetch a new subtitle even when the film has one |
| `--imdb-id ID`, `--language CODE` | `dl subs` only: the film's IMDb id for an ambiguous name (one video only); subtitle language, ISO 639-2 (default `eng`) |
| `--json` | Prints the result as one JSON line (every `dl` command) |
| `--help` | Usage for that command |

`dl tv` also falls back to KissKH on its own when the best torrent has fewer than
`tv.minSeeders` seeds and KissKH has the exact title. `dl tv --list` shows the numbered options and `--pick N` downloads one. When KissKH stops working, see [`docs/sources/kisskh.md`](docs/sources/kisskh.md).

PowerShell's native `-DryRun`, `-Interactive`, `-MaxResults N` and friends still work,
so existing scripts and habits keep running.

## Requirements

- **Windows** with PowerShell 5.1 or newer. This is built into Windows 10 and 11.
- **qBittorrent** with the Web UI enabled, for `dl anime`, `dl game`, `dl movie`,
  `dl tv`'s torrent path and `dl manga`'s volume path (set `qbittorrent.url` in the config; there is no login support yet, so enable "Bypass authentication for clients on localhost" in qBittorrent's Web UI options).
- **ffmpeg** (with ffprobe), required by `dl subs` to check subtitle timing against the audio; optional for `dl tv` to remux KissKH HLS streams to `.mp4` (without it they stay `.ts`).
- **7-Zip**, for `dlrom` to unpack archives.

Optional for `dlrom`: Motrix or AB Download Manager (faster, resumable downloads),
Steam ROM Manager (the Steam step), and Python 3 (only to rebuild the PS2 torrent
index). See [`dlrom/README.md`](dlrom/).

Nothing is hardcoded to one machine. Paths come from `config.json`, from live
drive detection, or from command-line options. The scripts work on a fresh setup.

## Config

Settings live in `%LOCALAPPDATA%\dlScripts\config.json`, one section per script:

```json
{
  "anime":  { "maxResults": 75, "autoAppendDualAudio": true, "preferredUploaders": ["judas", "cerebrus", "cleo", "animetime"] },
  "movie":  { "quality": "1080p", "maxResults": 15, "ytsBaseUrl": "https://yts.bz" },
  "tv":     { "minSeeders": 5, "maxResults": 50, "kisskhFallback": true, "kisskhBaseUrl": "https://kisskh.co", "kisskhSubLangs": ["en"], "kisskhMaxEpisodeGB": 8 },
  "manga":  { "minSeeds": 5, "chapterDelayMs": 500 },
  "qbittorrent": { "url": "http://localhost:8080" },
  "game":   { "maxResults": 10, "baseUrl": "https://appnetica.com" },
  "subs":   { "language": "eng", "maxTries": 5, "openSubtitlesUrl": "https://rest.opensubtitles.org", "yifyUrl": "https://yts-subs.com", "yifyDownloadUrl": "https://subtitles.yts-subs.com/subtitles" },
  "rom":    { "romsBase": "C:\\Emulation\\roms", "tempDir": "%TEMP%\\dlrom", "motrixRpcUrl": "http://localhost:16800/jsonrpc", "maxResults": 10, "pollIntervalMs": 2000, "steamSync": true, "srmExe": "", "srmRestartSteam": "auto", "srmEnableParser": true, "srmWrapperCmd": "", "abPort": 15151, "abDownloadDir": "", "abTimeoutSec": 1800, "vitaBuild": "emu", "jobKeepDays": 7 }
}
```

Each script sets itself up. If the file or its section is missing, it is created
with defaults and the run continues. Nothing crashes. New keys are added to
existing sections automatically on the next run.

**`useDriveMetadata`** defaults to `true`. When true, the destination is chosen at
runtime from the connected drives. Set it to `false` to always use the
`destination` field instead.

**Credentials:** `dl game` needs your appnetica login, stored once with `dl credential set appnetica` (prompts for the email and password; encrypted for your Windows user, or a private 0600 file on Linux). `dl credential list` shows the names stored, `dl credential remove <name>` deletes one. `dl game --list` needs no login. `dlrom` needs no account at all.

## Where files are saved

A separate service called **[drive-registry](../drive-registry)** picks the
destination drive. These scripts do not choose drives themselves.

That service keeps a central drive policy, writes a `drive-meta.json` onto each
connected drive, and answers "where should this media type go?".

It is a local HTTP API on `127.0.0.1`. Production uses port `9600`, dev uses
`9601`. `lib\DriveResolver.ps1` is a thin client for it.

The address is read from `DRIVE_REGISTRY_URL`, then a `driveRegistryUrl` key in
`config.json`, then the default `http://127.0.0.1:9600`.

**The service is optional.** If it is not running, or not installed, the scripts
do not fail. Each one falls back to a safe default:

1. Its configured `destination`.
2. A folder in your home directory: `~/Movies`, `~/TV`, `~/Games`,
   `~/Anime\Series`, `~/Anime\Movies`, `~/Books`, or `~/Emulation\roms`.

A `WARN` line tells you the fallback happened.

### How a drive is chosen

The service reads its `policy.json`. For each drive that file says which media
types it accepts, with a priority. Higher priority wins. A drive can be marked
`last_resort`.

For one media type:
1. Only drives that advertise a path for that type are considered.
2. They are ranked: non-last-resort first, then priority, then free space.

Unplugged drives are simply absent. So a torrent is never sent to a dead path.

See the drive-registry repo for the policy format.

To see all connected drives and their picks:

```
powershell -File lib\DriveResolver.ps1
```

## dlrom in brief

`dlrom` has the most moving parts. Full detail is in
[`dlrom/README.md`](dlrom/). The short version:

**Where the ROM goes.** In this order, first match wins:

1. `--dest PATH`, an override for this run.
2. `romsBase` from the config, if that folder exists.
3. The drive-registry API.
4. Asking you, but only with `--interactive`.

The ROM is filed under `<romsBase>\<console>`. Folder names follow EmuDeck's
layout, so PS1 becomes `psx`, GameCube becomes `gc`, Master System becomes
`mastersystem`, and Vita becomes `psvita`. Both the emulators and Steam ROM
Manager expect those names.

Without `--platform`, the console is taken from the search result. So a bare
`dlrom "Game"` still lands in the right folder, not a generic `\roms`.

**Unpacking.** Real archives (zip, 7z, rar, detected by file signature) are
unpacked. A raw ROM download is installed as-is instead of failing.

**PS Vita has two versions of every game.** `[Vita3K]` is for the emulator.
`[NoNpDrm]` is for a modded console. They are not interchangeable, and picking
wrong fails silently: it installs fine, then will not run.

dlrom takes the Vita3K build by default and keeps it as a `.zip`, because the
emulator imports the archive itself. Use `--vita console` for real hardware. If a
game has only one build, dlrom warns and takes it. The keep-it-zipped rule follows
the file actually chosen, not what you asked for.

**Steam.** After installing, dlrom adds the ROM through Steam ROM Manager. It
never writes a Steam shortcut itself, so running SRM later updates rather than
duplicating. If SRM is not installed, dlrom logs where the ROM went and carries
on. Skip it for one run with `--no-steam`.

**Freeing space.** Downloads clean up after themselves. But a worker that is
*killed* (reboot, task manager, power cut) cannot. `dlrom --clean` sweeps up:

```
dlrom --clean             # temp files, abandoned part-files, caches
dlrom --clean --dry-run   # preview only
dlrom --clean --all       # also clear finished job records
```

It never deletes a file a running job is using, and never touches your download
manager's folder or `~\Downloads`.

**No account needed.** The Repo shows a members-only message, but only in the
browser. A script never runs that JavaScript. dlrom has no login and stores no
credentials.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for the repo layout and conventions.

## License

[MIT](LICENSE).

## Disclaimer

These scripts automate downloads from third-party sites. Use them only for content
you are legally entitled to, such as personal backups of media you own. You are
responsible for following the laws where you live and the terms of the sites
involved.

---

# Notes for AI agents

This section is for AI agents working in this repo or calling these scripts.
Everything above still applies. This adds the rules that matter most to you.

## Rule 1: never wait for a download

Start the command. Report the result. Stop.

| Never do this | Why |
|---|---|
| Pass `--wait` to `dlrom` | It blocks until the download finishes. It exists for humans watching a progress bar. |
| Pass `--interactive` to anything | It waits for a keypress you cannot send. |
| Sleep, or poll in a loop | The download runs on its own. Polling wastes the user's time. |
| Re-run a command to check on it | That starts a second download. |

These files take minutes to hours. A blocked call means the user cannot talk to
you until it ends.

For the four torrent scripts, "added to qBittorrent" **is** the finished result.
Report it and stop.

For `dlrom`, the Job ID block **is** success. Report the Job ID and stop. Check
later with `dlrom --status <jobId>` only when the user asks.

`dl tv` can end either way. If it falls back to KissKH, or you passed `--asian`, it
returns a `started` result with a `jobId` instead of `queued`. Report the job id and stop. Check
with `dl status <jobId> --json` only when the user asks. An `upToDate` result means every episode is already on disk.

## Rule 2: pick the right script

Decide series or film before calling `dl anime` (`dl anime Title` is a series, `dl anime Title --movie` a film). TV anime and OVAs are `series`.
A standalone anime film is `movie`. This picks the save folder.

For a book or textbook, use `dl book "Title author"`. It downloads in the foreground and
returns a `saved` result with the file's path (or `upToDate` when the book is already in the library), so that result is
the finished signal. `dl book "Title author" --list` shows numbered candidates and `--pick <n>` downloads one.

For manga, manhwa and manhua, use `dl manga "Title"`. It picks the shelf and the source itself;
only add `--chapters` or `--volumes` when the user names one. A chapter download is a background
job: it returns a `started` result with a `jobId` (`dl status <jobId> --json`). A torrent returns `queued` (qBittorrent owns it) and a series with nothing missing returns `upToDate`. `--list` shows numbered options and `--pick <n>` takes one.

For Western comics (DC, Marvel, Image and so on), use `dl comics "Title"`. It picks the best GetComics post;
add `--all` only when the user wants every post of the series. It is a background job: it returns a
`started` result with a `jobId` (`dl status <jobId> --json`). `--list` shows numbered candidates and `--pick <n>` takes one.

Always pass `--platform` to `dlrom`. Only leave it out if nothing was found.

For Korean, Chinese, Thai and other Asian live-action series, use `dl tv "Name" --asian`.
Their torrents are rarely seeded. Plain `dl tv "Name"` still reaches KissKH through the
low-seeder fallback, but only on an exact title match.

## Rule 3: read the job state before reporting

| Status | What to tell the user |
|---|---|
| `pending` | It is starting. |
| `running` | `dlrom`: give the percent and the `step`. `dl tv`: run `dl status <id> --json` and give the job's `progress` (done and total bytes, speed, ETA) and `current` episode. `dl manga`: run `dl status <id> --json` and give the job's `progress` (chapters done and total) and `current` chapter. `dl comics`: run `dl status <id> --json` and give the job's `progress` (done and total bytes, speed, ETA) and `current` file. |
| `completed` | It finished. |
| `failed` | Read the `message` field and say why. |
| `orphaned` | The worker died. Nothing is running. Offer to run it again. |

If a job is `failed` or `orphaned`, do not keep checking it.

## File layout

```
dl-scripts/
├── dlrom.cmd
├── lib/
│   ├── DriveResolver.ps1    ← shared: config setup + drive-registry API client
│   ├── Platform.ps1         ← shared: OS detection and per-platform paths
│   └── Detach.ps1           ← shared: launch a detached background worker
└── dlrom/
    ├── Constants.ps1        ← shared values (job names, extensions, regions, Vita markers)
    ├── Common.ps1           ← shared helpers (config, timestamps, region and Vita ranking)
    ├── Add-ROM.ps1          ← orchestrator + worker entry point (-JobFile)
    ├── Jobs.ps1             ← job state, starting the worker, --status and --jobs
    ├── Clean.ps1            ← --clean, and the rule that protects live jobs
    ├── RomPipeline.ps1      ← download, unpack, install, Steam (worker and --wait share it)
    ├── Logging.ps1          ← Write-Log, progress lines, formatters
    ├── RetroGameTalk.ps1    ← search and link discovery
    ├── Downloaders.ps1      ← download backends and dispatcher
    ├── RomFiles.ps1         ← unpacking and ROM install
    ├── SteamRomManager.ps1  ← Steam ROM Manager sync
    ├── QbitTorrent.ps1      ← qBittorrent client (PS2 torrent fallback, Telegram torrent wait)
    ├── TorrentInstall.ps1   ← per-console rules for filing a finished Telegram torrent
    ├── TelegramJob.ps1      ← Telegram worker (wait, install, Steam), --resume, auto-resume
    ├── Ps2TorrentIndex.ps1  ← PS2 torrent fallback
    ├── ps2_torrent.py       ← torrent index parser (Python helper)
    ├── Ps2Serial.ps1        ← PS2 serial lookup and the [HANDOFF] line
    ├── tests/               ← Pester suites and fixtures
    └── README.md
```

`dlrom` is split into modules that its main script loads. Every other tool is a `dl` command in the `DlScripts` module under `src/` (see `docs/architecture.md`).

## How the CMD wrappers behave

- They use `%~dp0` to find the `.ps1` next to them. So the scripts work from any
  directory, whatever PATH says.
- They call PowerShell with `-NoProfile`. The user's profile is irrelevant here,
  and loading it is slow and adds noise to stdout.
- **The `.cmd` files must keep CRLF line endings.** `.gitattributes` enforces
  this. `cmd.exe` finds a `goto` label by jumping to a byte offset. With LF-only
  endings that jump lands mid-line once the file grows, and the label is reported
  "not found". The failure is silent and depends on file length, so it shows up as
  one subcommand breaking after an unrelated edit made the file longer.

### What each wrapper accepts

Only `dlrom.cmd` is left; every other tool is a `dl` command whose flags come from its function signature.

- `dlrom.cmd`: `"Query"` plus the options listed in
  [`dlrom/README.md`](dlrom/#flags). It also takes the subcommands `--status`, `--resume`,
  `--jobs`/`--list` and `--clean`. Those are matched before `%1` is treated as a game
  name, because none of them carry one.
- **Native PowerShell flags still pass through.** Anything starting with a single `-`
  goes straight to the `.ps1`, and the parser knows which of them take a value, so
  `dlrom "Name" -MaxResults 5` no longer reads `5` as a second positional.
- **An unknown `--flag` is an error, not a no-op.** Silently ignoring one meant a typo
  in `--dry-run` turned a preview into a real download.

## How dlrom's background worker starts

The worker is the same `Add-ROM.ps1`, re-run with `-JobFile <path>`.

Job state and logs go to `%LOCALAPPDATA%\dlScripts\jobs\rom\<id>.json` and
`<id>.log`. Read the JSON directly if `--status --json` is inconvenient.

The worker starts through raw `ProcessStartInfo` with `CreateNoWindow` and
`UseShellExecute=$false`, and `cmd` redirects its output to the log file. Two
details are load-bearing:

1. PowerShell's `Start-Process` cannot set `CreateNoWindow`, so it flashes a
   console window.
2. The worker must not inherit the caller's console handles. If it does,
   `dlrom.cmd` stays tied to the worker and the caller's terminal hangs. Avoiding
   that is the entire reason this design exists.

The worker's stdin is redirected and closed. So a stray prompt hits end-of-file
and fails fast instead of blocking forever.

Finished jobs are deleted after `jobKeepDays` (default 7). Running jobs are never
deleted. `--wait` runs the identical pipeline in the foreground and still writes a
job file, so the two modes cannot drift apart.

## When editing scripts

- Logic goes in the `.ps1` files. The `.cmd` files only parse arguments and call
  PowerShell.
- `Initialize-DlConfig` lives in `lib\DriveResolver.ps1` and is loaded by each
  script.
- `Resolve-MediaPath` (same file) is only a client for the drive-registry API. It
  does no drive scanning or ranking. To change how drives are ranked, or to add a
  drive, edit the [drive-registry](../drive-registry) policy, not these scripts.
- All scripts log through `Write-Log` with the levels `INFO`, `SUCCESS`, `WARN`,
  `ERROR` and `DEBUG`. In `dlrom`, `DEBUG` is hidden unless you pass `--verbose`,
  and `--quiet` hides routine `INFO`.
