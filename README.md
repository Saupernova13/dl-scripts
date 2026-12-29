# dl-scripts

Ten PowerShell scripts that search for media, download it, and put it where it
belongs.

Runs on **Windows and Linux**, including the **Steam Deck**.

| Script | Downloads | From | Using |
|--------|-----------|------|-------|
| `dl anime` ([architecture](docs/architecture.md)) | Anime series and films | nyaa.si | qBittorrent |
| `dl book` ([architecture](docs/architecture.md)) | Books, novels and textbooks | Library Genesis | direct download (resumable), in the foreground |
| `dl comics` ([architecture](docs/architecture.md)) | Western comic books | GetComics | direct download (resumable) in a background job |
| `dl game` ([architecture](docs/architecture.md)) | PC games | appnetica.com | qBittorrent |
| `dl link` ([architecture](docs/architecture.md)) | Any file a pasted link leads to (`dl <link>` works too) | the link itself | direct download (resumable) in a background job; qBittorrent for magnet and .torrent links |
| `dl manga` ([architecture](docs/architecture.md)) | Manga, manhwa and manhua | nyaa.si (volumes), Weeb Central (chapters) | qBittorrent, or in-memory download into .cbz files in a background job |
| `dl movie` ([architecture](docs/architecture.md)) | Movies | YTS | qBittorrent |
| `dl subs` ([architecture](docs/architecture.md)) | Subtitles for films that have none, synced to the audio | OpenSubtitles, YIFY Subtitles | ffmpeg |
| `dl tv` ([architecture](docs/architecture.md)) | TV shows, incl. Asian drama | The Pirate Bay, KissKH ([upkeep](docs/sources/kisskh.md)) | qBittorrent, or direct download (resumable, HLS) in a background job |
| `dl rom` ([guide](docs/tools/rom.md)) | Console ROMs | retrogametalk.com/repo, the PS2 Redump archive, NSWTL Telegram bots | direct download (resumable) in a background job; qBittorrent for torrents |

`dl rom` does more than download. It unpacks the ROM, installs it into the right
emulator folder, and adds it to Steam.

## Setup

### Windows

Requires Windows PowerShell 5.1 (built in) or PowerShell 7.

1. Add this repo's root folder to `PATH`.
2. Run it from any terminal - `dl` resolves to `dl.cmd`.

### Linux and Steam Deck

Requires **PowerShell 7**. On an immutable OS like SteamOS there is nothing to install
system-wide - extract the tarball into your home directory:

```sh
mkdir -p ~/.local/pwsh ~/.local/bin
url=$(curl -fsSL https://api.github.com/repos/PowerShell/PowerShell/releases/latest \
  | grep -o 'https://[^" ]*-linux-x64\.tar\.gz')
curl -fsSL "$url" | tar zx -C ~/.local/pwsh
chmod +x ~/.local/pwsh/pwsh
```

Then link `pwsh` and this repo's `dl` launcher into a folder on `PATH`, such as `~/.local/bin`:

```sh
ln -s ~/.local/pwsh/pwsh ~/.local/bin/pwsh
ln -s /path/to/dl-scripts/bin/dl ~/.local/bin/dl
```

Paths follow each platform's conventions with no configuration: `%LOCALAPPDATA%\dlScripts`
on Windows, `~/.config/dlScripts` and `~/.local/share/dlScripts` on Linux. On a Steam Deck,
`dl rom` reads EmuDeck's own `settings.sh`, so ROMs land wherever EmuDeck was pointed -
usually the SD card - without you configuring anything.

### Steam Deck: Game Mode

Downloads work normally in Game Mode. The **Steam ROM Manager step does not** - in Game
Mode Steam *is* the session, so it cannot be shut down, and SRM would add the shortcut but
silently drop its categories.

So `dl rom` first tries to borrow the desktop for about a minute (`rom.srmAutoSwitchSession`), and
otherwise queues that step and applies it when you next enter Desktop Mode:

```sh
ls ~/.local/share/dlScripts/srm-queue   # what is waiting
dl steam-sync            # apply it now (refuses while Game Mode is active)

bin/dl-install-autostart      # apply it automatically on Desktop Mode login (--remove, --status)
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
dl rom "Zelda" --platform n64
dl rom "Danganronpa V3" --platform vita
dl rom "Mario Kart 8" --platform switch      # Telegram bot only
dl rom "Astro Bot" --platform ps5 --to ps5    # a jailbroken PS5 downloads and installs it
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
| `dl rom` | a worker has started (a `started` result with the job id), or the result is `upToDate` | `dl status <jobId>` or `dl jobs` |

`dl tv` and `dl anime` file torrent episodes into `<Show>\Season NN` (anime: `<Show>`), reusing an existing show folder. `dl tv` files KissKH episodes as `<Title>\<Title> S01E<NN>.mp4` with `.<lang>.srt` beside them.

Running the same `dl tv` (KissKH), `dl manga` (chapters), `dl comics` or `dl rom` command again while its job is unfinished returns the same `jobId` and continues the job if it was paused.

The torrent scripts hand the file to qBittorrent. qBittorrent owns the download
and is where you watch it. They need no job system of their own.

`dl rom`, `dl tv` when it uses KissKH, `dl manga` when it downloads chapters, and `dl comics`, download over HTTP themselves. So they run
a background worker and track it as a job:

```
$ dl rom "Gran Turismo 4" --platform ps2
  Job ID:   a3f9c21b8e04
  Check:    dl status a3f9c21b8e04
$                                          # returns here; the worker keeps going

$ dl status a3f9c21b8e04
  Status:     running
  Step:       downloading
  Progress:   [########............] 41%
```

## Pause, resume and remove

`dl pause`, `dl resume` and `dl remove` work on every download `dl` starts: a background job, or a torrent in
qBittorrent (and on anything else in qBittorrent). Name it by its id (`dl jobs` shows job ids; a torrent's
id is the first 12 characters of its hash) or by some words of its name.

```
dl pause a3f9c21b8e04          # stops the worker; what it has downloaded stays
dl resume a3f9c21b8e04         # starts the worker again in the background and returns at once
dl remove "gran turismo"       # stops it and deletes its unfinished files; finished files stay
dl remove 7c1d09ab42ef --files # a torrent only, by id: also deletes its finished files
```

- When a name matches more than one download, nothing is changed. The matches are listed with their ids; repeat
  the command with one id. A name matches when every word of it is a whole word of the title.
- `dl pause` on a job stops its worker process. The job is stored as `paused` and is never cleaned up or expired.
  `dl resume` also continues a failed or orphaned job and a stopped torrent.
- `dl remove` keeps every finished file. `--files` is the only way to delete finished files, it only works
  with an id and only for a torrent, and it is permanent.
- `dl remove` also deletes the show folder (and its season folder) of a tv or anime download when it is left empty.
- A ROM that is being put in place or added to Steam cannot be paused or removed; wait a minute and try again.

**No command prompts you.** Use `--list` to see the numbered options and `--pick <n>` to take one.
Without them, they choose the best match and continue. A run with no console
attached never stops to ask a question. It fails with an explanation instead.

## Seeing what is available, without downloading

`--list` means the same thing everywhere: run the search, show the numbered options and
what would be taken, then stop. Nothing is queued, spawned or written.

```
dl anime Frieren --list
dl game "Spider-Man" --list
dl subs "D:\Movies" --list
dl rom "Crash Bandicoot" --platform ps1 --list
```

`dl anime Frieren --list` shows the numbered torrents (score, tags, where each would be filed) and `--pick <n>` queues one; it has no `--dry-run`. `dl book` has no `--dry-run`: `dl book "Gods and Generals Shaara" --list` shows the numbered candidates and where each would be filed, and `--pick <n>` downloads one of them. It never prompts. `dl movie "Inception" --list` works the same way (one numbered line per movie, the default marked), with `--quality` choosing the preferred resolution. Each item carries `titleMatch` (false when the title does not contain the query), `imdb` and `plot`, and a download whose title does not match logs a warning with the plot and IMDb link but still goes ahead.

`dl subs "D:\Movies" --list` shows per film what it would download or retime and writes nothing; it has no `--dry-run` either.

- `dl manga --list` shows the numbered options from both sources (the Weeb Central chapters first, then the nyaa.si torrents) and downloads nothing; `--pick <n>` downloads one. It has no `--dry-run`.
- `dl comics --list` shows the ranked GetComics matches (with `--all`, the posts it would fetch) and downloads nothing; `--pick <n>` downloads match `n`. It has no `--dry-run`.
- `dl rom --list` shows the numbered options of the first source that has any (The Repo, the PS2 archive or the console's Telegram bot); `--pick <n>` downloads one. It has no `--dry-run`.

A mistyped flag is rejected rather than ignored: it stops and tells you the option is not recognised.

### Flags

Kebab-case is the documented style across every command:

| Flag | Effect |
|---|---|
| `--list` | Search and report the numbered options; download nothing |
| `--dest PATH` | Override the destination |
| `--max-results N` | Cap how many results are considered |
| `--quality Q` | Preferred resolution, `dl movie` only (default `1080p`; `720p`, `2160p`/`4k`, `3D`) |
| `--list`, `--pick N` | `dl tv`, `dl manga`, `dl comics`, `dl book`, `dl movie`, `dl anime`, `dl game`, `dl rom`: list the numbered candidates, then download one (no `--dry-run`) |
| `--movie` | `dl anime` only: a film, saved loose in the anime movie root (the default is a series) |
| `--trusted-only`, `--filter TEXT` | `dl anime` only: trusted nyaa uploaders only; extra search words (replaces the automatic "dual audio") |
| `--episodes RANGE` | `dl tv` with KissKH only: `3`, `1-4`, `5-` |
| `--to ps5` | `dl rom` only: a jailbroken PS5 downloads and installs the game itself ([guide](docs/tools/rom.md#to-the-ps5)) |
| `--vita emu\|console\|any`, `--source auto\|rgt\|telegram`, `--platform NAME`, `--region NAME` | `dl rom` only: the Vita build, where to look, the console and the preferred region |
| `--chapters`, `--volumes` | `dl manga` only: force Weeb Central chapters or nyaa.si volume torrents |
| `--from N`, `--to N` | `dl manga` only: chapter range (implies `--chapters`) |
| `--shelf manga\|manhwa\|webtoons` | `dl manga` only: override the shelf picked from the Weeb Central type |
| `--all` | `dl comics` only: every post of the matched series, oldest first, not just the best one |
| `--check`, `--force` | `dl subs` only: also verify and retime the subtitle files already there; fetch a new subtitle even when the film has one |
| `--imdb-id ID`, `--language CODE` | `dl subs` only: the film's IMDb id for an ambiguous name (one video only); subtitle language, ISO 639-2 (default `eng`) |
| `--json` | Prints the result as one JSON line (every `dl` command) |
| `--help` | Usage for that command |

`dl tv` also falls back to KissKH on its own when the best torrent has fewer than
`tv.minSeeders` seeds and KissKH has the exact title. `dl tv --list` shows the numbered options and `--pick N` downloads one. Torrents whose show name is the query rank first; each torrent item carries `titleMatch` (false when the show name is not the query, as "Cold Case Files" for "Cold Case"), `dl tv` also puts `titleMatch` in its result, and a download of another show's name logs a warning but still goes ahead. A pack of several seasons ("Season 1 to 7") is tagged MULTIPLE SEASONS and filed in the show folder. When KissKH stops working, see [`docs/sources/kisskh.md`](docs/sources/kisskh.md).

PowerShell's native `-DryRun`, `-Interactive`, `-MaxResults N` and friends still work,
so existing scripts and habits keep running.

## Requirements

- **Windows** with PowerShell 5.1 or newer (built into Windows 10 and 11), or **Linux** with PowerShell 7.
- **qBittorrent** with the Web UI enabled, for `dl anime`, `dl game`, `dl movie`,
  `dl tv`'s torrent path, `dl manga`'s volume path and `dl rom`'s torrent sources (the PS2 archive and Telegram). `qbittorrent.url` is optional: left blank, the Web UI port is read from qBittorrent's own settings (native or Flatpak), then `http://localhost:8080`. There is no login support, so enable "Bypass authentication for clients on localhost" in qBittorrent's Web UI options).
- **ffmpeg** (with ffprobe), required by `dl subs` to check subtitle timing against the audio; optional for `dl tv` to remux KissKH HLS streams to `.mp4` (without it they stay `.ts`).
- **7-Zip**, for `dl rom` and `dl comics` to unpack archives. On Fedora and Bazzite also **unrar**, because their 7-Zip cannot open rar.

Optional for `dl rom`: Steam ROM Manager (the Steam step) and, for Telegram, an API id and hash
(`dl credential set telegram`, then `dl telegram login --phone +<number>`). See [`docs/tools/rom.md`](docs/tools/rom.md).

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
  "qbittorrent": { "url": "" },
  "game":   { "maxResults": 10, "baseUrl": "https://appnetica.com" },
  "subs":   { "language": "eng", "maxTries": 5, "openSubtitlesUrl": "https://rest.opensubtitles.org", "yifyUrl": "https://yts-subs.com", "yifyDownloadUrl": "https://subtitles.yts-subs.com/subtitles" },
  "rom":    { "maxResults": 10, "vitaBuild": "emu", "steamSync": true, "srmExe": "", "srmWrapperCmd": "", "srmRestartSteam": "auto", "srmEnableParser": true, "srmDeferInGameMode": true, "srmReturnToGameMode": true, "srmAutoSwitchSession": true, "ps2TorrentEnabled": true, "ps2TorrentPath": "", "ps2TorrentTimeoutSec": 14400, "ps2GameIndexPath": "", "telegramBots": {}, "telegramBotPassword": "", "telegramFallback": true, "telegramReplyTimeoutSec": 30, "telegramMinSendGapSec": 3, "telegramMaxPages": 4, "telegramTorrentTimeoutSec": 86400, "telegramStallTimeoutSec": 3600 }
}
```

Each script sets itself up. If the file or its section is missing, it is created
with defaults and the run continues. Nothing crashes. New keys are added to
existing sections automatically on the next run.

**`useDriveMetadata`** defaults to `true`. When true, the destination is chosen at
runtime from the connected drives. Set it to `false` to always use the
`destination` field instead.

**Credentials:** `dl game` needs your appnetica login, stored once with `dl credential set appnetica` (prompts for the email and password; encrypted for your Windows user, or a private 0600 file on Linux). `dl credential list` shows the names stored, `dl credential remove <name>` deletes one. `dl game --list` needs no login. `dl rom` needs no account for The Repo; its Telegram source needs `dl credential set telegram` (user name = API id, password = API hash) and a one-time `dl telegram login`.

## Where files are saved

A separate service called **[drive-registry](../drive-registry)** picks the
destination drive. These scripts do not choose drives themselves.

That service keeps a central drive policy, writes a `drive-meta.json` onto each
connected drive, and answers "where should this media type go?".

It is a local HTTP API on `127.0.0.1`. Production uses port `9600`, dev uses
`9601`. `Clients/DriveRegistry.ps1` is a thin client for it.

The address is read from `DRIVE_REGISTRY_URL`, then a `driveRegistryUrl` key in
`config.json`, then the default `http://127.0.0.1:9600`.

**The service is optional.** If it is not running, or not installed, the scripts
do not fail. Each one falls back to a safe default:

1. Its configured `destination`.
2. A folder in your home directory: `~/Movies`, `~/TV`, `~/Games`,
   `~/Anime\Series`, `~/Anime\Movies`, `~/Books`, `~/Emulation\roms`, or `~/Downloads` (`dl link`, which never asks the service).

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

## dl rom in brief

The full behaviour spec is [`docs/tools/rom.md`](docs/tools/rom.md). The short version:

**Where the ROM goes.** In this order, first match wins:

1. `--dest PATH`, an override for this run.
2. `destinations.rom` from the config.
3. EmuDeck's `romsPath`, if that folder exists.
4. The drive-registry API, then `~/Emulation/roms`.

The ROM is filed under `<root>\<console>`. Folder names follow EmuDeck's
layout, so PS1 becomes `psx`, GameCube becomes `gc`, Master System becomes
`mastersystem`, and Vita becomes `psvita`. Both the emulators and Steam ROM
Manager expect those names.

Without `--platform`, the console is taken from the search result. So a bare
`dl rom "Game"` still lands in the right folder, not a generic `\roms`.

**Unpacking.** Real archives (zip, 7z, rar and split parts such as `.part1.rar`, detected by file
signature) are unpacked when there is nothing in the download to file as it is. Every file of the
game is kept: a disc image's `.cue` with all its tracks, every disc of a set. A download that cannot
be filed stays on disk, and the job says where. Arcade, DOS, Windows and ScummVM games stay zipped.
A raw ROM download is installed as-is instead of failing.

**PS Vita has two versions of every game.** `[Vita3K]` is for the emulator.
`[NoNpDrm]` is for a modded console. They are not interchangeable, and picking
wrong fails silently: it installs fine, then will not run.

`dl rom` takes the Vita3K build by default and keeps it as a `.zip`, because the
emulator imports the archive itself. Use `--vita console` for real hardware. If a
game has only one build, it warns and takes it. The keep-it-zipped rule follows
the file actually chosen, not what you asked for.

**Steam.** After installing, `dl rom` adds the ROM through Steam ROM Manager. It
never writes a Steam shortcut itself, so running SRM later updates rather than
duplicating. If SRM is not installed, it logs where the ROM went and carries
on. Skip it for one run with `--no-steam`.

**Freeing space.** Downloads clean up after themselves. But a worker that is
*killed* (reboot, task manager, power cut) cannot. `dl clean` sweeps up:

```
dl clean --list   # preview only
dl clean          # working folders, torrent staging leftovers, caches
dl clean --all    # also clear finished job records and logs
```

It never deletes anything a running or resumable job is using.

**Where a release is filed.** `dl episode-folder <release name> --root <library> [--anime] [--json]` prints the show
folder the release belongs in (`<library>\<Show>\Season NN`, or `<library>\<Show>` for a complete series or with
`--anime`), reusing an existing folder such as `Show (2021)`. It creates nothing; `notFound` (exit 2) means no show
name could be read. The sys-mon watchdog uses it to file loose episodes.

**Telegram.** `dl telegram login --phone +<number>` then `--code <code>` (`--password` for two-step
verification); `dl telegram status` and `logout`.

**No account needed for The Repo.** The Repo shows a members-only message, but only in the
browser. A script never runs that JavaScript.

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
| Sleep, or poll in a loop | The download runs on its own. Polling wastes the user's time. |
| Re-run a command to check on it | That starts a second download. |

These files take minutes to hours. A blocked call means the user cannot talk to
you until it ends.

For the four torrent scripts, "added to qBittorrent" **is** the finished result.
Report it and stop.

For `dl rom`, the `started` result with a job id **is** success. Report the job id and stop. Check
later with `dl status <jobId> --json` only when the user asks. `--list` shows the numbered options and `--pick <n>` takes one; `upToDate` means the game is already installed.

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

For any other file a user pastes a link to, run `dl "<url>"` (the same as `dl link "<url>"`). It is a background job: it returns a `started` result with a `jobId`; quotes are needed when the link has an &. A page that is not a file is refused.

Always pass `--platform` to `dl rom`. Only leave it out if nothing was found.

For Korean, Chinese, Thai and other Asian live-action series, use `dl tv "Name" --asian`.
Their torrents are rarely seeded. Plain `dl tv "Name"` still reaches KissKH through the
low-seeder fallback, but only on an exact title match.

## Rule 3: read the job state before reporting

| Status | What to tell the user |
|---|---|
| `pending` | It is starting. |
| `running` | `dl rom`: run `dl status <id> --json` and give the job's `progress` and `current` file. `dl tv`: run `dl status <id> --json` and give the job's `progress` (done and total bytes, speed, ETA) and `current` episode. `dl manga`: run `dl status <id> --json` and give the job's `progress` (chapters done and total) and `current` chapter. `dl comics`: run `dl status <id> --json` and give the job's `progress` (done and total bytes, speed, ETA) and `current` file. |
| `paused` | Someone paused it. Nothing is running. Offer `dl resume <id>`. |
| `completed` | It finished. |
| `failed` | Read the `message` field and say why. |
| `orphaned` | The worker died. Nothing is running. Offer to run it again. |

If a job is `failed` or `orphaned`, do not keep checking it.

To stop a download the user no longer wants, use `dl pause <id>` (keeps it) or `dl remove <id>` (deletes its
unfinished files). Never kill a worker process or delete job files by hand. With several matches nothing
changes, so pick an id from the list. Use `--files` only when the user asked for the finished files of a
torrent to be deleted: that is permanent.

## File layout

```
dl-scripts/
â”œâ”€â”€ dl.cmd, dl.ps1           â† Windows launchers for `dl`
â”œâ”€â”€ bin/                     â† Linux and Steam Deck: dl, dl-install-autostart, dl-steam-sync-autostart
â”œâ”€â”€ src/DlScripts/           â† the one module (Core, Clients, Tools/<tool>, Cli)
â”œâ”€â”€ tests/                   â† Pester suites and fixtures, mirroring src/
â””â”€â”€ docs/                    â† architecture, ADRs, job store, tools/rom.md, sources
```

Every tool is a `dl` command in the `DlScripts` module under `src/`: its flags come from its
function signature. See `docs/architecture.md` for the layers and `CONTRIBUTING.md` for the rules.

## How a background worker starts

A tool that hands work to a worker returns a `started` result and registers the worker with
`Register-DlCommand -Worker`. The job record and log live in `%LOCALAPPDATA%\dlScripts\jobs\`
(`~/.local/share/dlScripts/jobs/` on Linux); read the JSON directly if `dl status <id> --json` is
inconvenient. The worker is started detached (a hidden process on Windows, `systemd-run --user` on
Linux) with stdin closed, so a stray prompt fails fast instead of blocking forever, and the
caller's terminal never stays tied to a download that runs for hours. `dl pause <id>` stops the
worker and `dl resume <id>` starts a new one detached and returns at once (it re-runs a paused, failed or
orphaned job); the detached worker is the hidden command `dl worker <id>`. Details: `docs/job-store.md`.

## When editing scripts

- All logic is in `src/DlScripts/`; `dl.cmd` and `bin/dl` only start PowerShell.
- A client talks to one external service and nothing else; a tool chooses where files go
  (`Resolve-DlDestination`) and which config it reads.
- `Resolve-DlDestination` is only a client for the drive-registry API. It does no drive scanning or
  ranking. To change how drives are ranked, or to add a drive, edit the
  [drive-registry](../drive-registry) policy, not these scripts.
- All code logs through `Write-DlLog` with the levels `INFO`, `SUCCESS`, `WARN`, `ERROR` and `DEBUG`;
  `--verbose` shows `DEBUG` and `--quiet` hides routine `INFO`.