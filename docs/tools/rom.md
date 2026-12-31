# dl rom

Finds one console game, downloads it in the background, installs it into the console's folder and adds it to
Steam. Code: `src/DlScripts/Tools/Rom/`; clients: `Clients/RetroGameTalk.ps1`, `Clients/InternetArchive.ps1`,
`Clients/Telegram/`, `Clients/NswtlBot.ps1`, `Clients/TelegramBot.ps1`, `Clients/QBittorrent.ps1`; tests: `tests/Tools/Rom/`.

```
dl rom "Game Name" [--platform NAME] [--region NAME] [--vita emu|console|any] [--source auto|rgt|telegram]
                   [--sort ORDER] [--list] [--pick N] [--dest PATH] [--no-extract] [--no-steam]
dl rom "Game Name" --platform NAME --to ps5 [--list | --pick N]   # see "To the PS5" below
dl telegram login --phone +27821234567      # sends the code
dl telegram login --code 12345 [--password <2FA>]
dl telegram status | logout
dl steam-sync [--no-game-mode]              # Steam ROM Manager pass / drain of the deferred queue
dl clean [--list] [--all]                   # also removes what dl rom leaves behind
dl status <id> | dl jobs                     # the shared job commands
dl pause <id> | dl resume <id> | dl remove <id>   # see "Pause, resume and remove" below
```

The command never waits for a download: it returns `started` with a job id in seconds. `--list` shows the numbered
options of the first source that has any and downloads nothing; `--pick N` takes one of them; a game already in the
console folder is `upToDate`; nothing found is `notFound` (exit 2). A pick is validated first (`--pick` out of range
is a usage error, exit 3).

## Sources

`--source auto` (default) tries, in order:

1. **The Repo** (`retrogametalk.com/repo/`): search, then the game page's download links. No account is needed; the
   members-only wall is browser JavaScript. The Repo now sends searches to its login page (issue #15):
   the search then finds nothing and the run moves on to the next source.
2. **The PS2 Redump archive torrent** (PS2 only, only when The Repo has nothing): one file of the archive through
   qBittorrent. Every word of the query must appear in the title, numbers count; demos, betas and prototypes are
   rejected; special editions (FES, Undub, Director's Cut, GOTY) are skipped unless the query names one; region order
   is `--region`, USA, World, Europe, Japan. With no confident match it lists the closest titles for `--pick`.
3. **The Wii Redump set on archive.org** (Wii only, only when The Repo has nothing): the six
   `Wii-Redump-2024-Individual-Games-Part1..6` items, 3,740 verified discs, one `.zip` each holding the disc as
   `.rvz` (Dolphin's compressed format, which Steam ROM Manager's Dolphin parser lists). The file lists are read into
   `<data root>\cache\wii-index.json` and re-read after 30 days (an old index is kept when archive.org does not
   answer). Matching is the PS2 archive's; the zip downloads as a web job (resumable) and is unpacked and filed like
   any other. archive.org is slow: about 0.35 MB/s on average in testing (it swings between 0.05 and 1.3), so a 4 GB
   download can take three hours; `--source telegram` asks the bot instead.
4. **The console's NSWTL Telegram bot** (`telegramFallback`): the bot is asked through the native Telegram client
   (below); the picked result's `.torrent` goes to qBittorrent.

Consoles The Repo does not carry (Switch, 3DS, PS3, PS4, PS5, Xbox 360, Xbox, Wii U) go straight to Telegram.
`--source rgt` is The Repo only; `--source telegram` is the bot only and needs `--platform`. Both archives need
`--platform` (`ps2`, `wii`), and so does a `--pick` after a `--list` that came from one; the `--list` hint repeats it.
The archive matcher ignores accents and doubled vowels, so `Okami` finds Redump's `Ookami`.

`--platform` takes the names in `dl rom --help` (aliases such as `nsw`, `x360` are folded in); the folder names match
EmuDeck's layout (PS1 is `psx`, GameCube `gc`, Master System `mastersystem`, Vita `psvita`). `--region` is one of
`usa`, `europe`, `japan`, `world`, `korea`. The default pick prefers the base game over an edition or demo, then the
requested region, then the fewest extra words; it never returns nothing when only an edition exists (the PS2 archive
is stricter).

### PS Vita: two builds of every game

| Marker in the file name | Runs on | Installed |
|---|---|---|
| `[Vita3K]` | the Vita3K emulator | as the downloaded `.zip`, never unpacked (Vita3K imports the zip) |
| `[NoNpDrm]` | a modded Vita | unpacked and kept whole in `psvita\<Title>\` |

`--vita emu` (default, `rom.vitaBuild`), `console` or `any`. Without `--platform`, `--vita` implies the Vita
catalogue. When the build asked for does not exist the other one is taken with a warning; whether the zip is kept
follows the file actually chosen. Extra files that are not the game (`AR Cards.zip`) are dropped. The Telegram bot
only serves NoNpDrm builds: `--vita emu` there proceeds with a warning and records `build: console`.

## Where ROMs are installed

`--dest`, then `destinations.rom`, then EmuDeck's `romsPath` (read from `%APPDATA%\EmuDeck\settings.ps1` or
`~/emudeck/settings.sh`) when that folder exists, then the drive registry (`rom_path` in `drive-meta.json`) and the
home fallback (`Resolve-DlDestination -Media rom`). The ROM goes to `<root>\<console folder>`.

Every job works in `<root>\.dl-rom-torrent\<jobId>` and a torrent downloads to `<root>\.dl-rom-torrent\<folder>`,
both beside the ROMs, so the final move is a rename. A name is cleaned of characters that break Steam launch commands;
the track names inside a `.cue` or `.gdi` follow.

## The job

`dl rom` creates a job (tool `rom`, state `kind` = `web`, `torrent` or `telegram`) and starts the worker detached. The
worker is `Invoke-DlRomJob` (registered with the command); `dl resume <id>` re-runs a paused, failed or orphaned job (it starts the
worker in the background and returns at once) and goes back to waiting on the same torrent. `dl status <id>` shows progress and, for a PS2 game, the handoff line.

- **Web:** each link is downloaded with the module's HTTP engine (resumable) and filed by the console's rule (below).
  Done links are not fetched again on a resume. A link that cannot be installed fails the job with its name and the
  reason, and the download stays in the job's working folder; `dl resume` tries it again.
- **Torrent (PS2 archive):** the torrent is added stopped, only the one file is selected, and the entry is removed
  afterwards (data kept). The file is filed like a web download. A failed install deletes nothing: `dl resume` adds
  the torrent again and it finds its data. A torrent qBittorrent already had only gets that file's priority raised,
  the file is copied, and the entry is never touched.
- **Telegram:** qBittorrent must be running with its Web UI enabled (the job does not start it; the job fails with
  `qBittorrent is not reachable` and `dl resume` retries). The worker waits for the whole torrent; it fails on the
  `error`/`missingFiles` state, when the torrent is removed, after `telegramStallTimeoutSec` without new bytes
  (`stalled: no progress for ...`) or at `telegramTorrentTimeoutSec`. A stalled torrent stays in qBittorrent. A torrent
  the job added is removed from qBittorrent (data kept) before the content is moved into place, so nothing seeds; a
  torrent qBittorrent already had is copied and left alone. The content's path is saved on the job before the entry is
  removed, so `dl resume` after a failed install files from it without waiting.
- **Steam:** the console folder is added to Steam unless `--no-steam`, `rom.steamSync` is off or the console has no
  Steam parser. A failure is only a warning.
- **Result:** `Installed: <path>`, or `Installed - manual step: <note>`. When nothing could be installed the job
  fails with the reason and the data stays where it is (never deleted by the job). After a good install a file of 1 MB
  or more that was not filed is kept, and the note names it and the folder.

### Where each console's download is filed

Rules per console folder (`Tools/Rom/RomInstall.ps1`); anything not listed uses the generic rule. The same rules file
web downloads, torrents and the PS2 archive.

| Folder | Strategy | Result | Steam |
|---|---|---|---|
| `switch` | folder | A folder (base, updates, DLC) moves whole to `switch\<Title>\`; a lone `.nsp/.xci/.nsz/.xcz` is filed flat. | yes |
| `n3ds` | files | `.3ds .cci .cxi .3dsx .app .cia` flat in `n3ds\`, archives unpacked; a `.cia`-only torrent carries a note (install it in Azahar). | yes |
| `ps3` | gamedir | The shallowest folder holding `PS3_GAME` becomes `ps3\<Title>.ps3\`; only a `.pkg`/`.iso` is kept as a manual step. | extracted game only |
| `xbox360` | files | `.iso` flat; otherwise the folder holding `default.xex` (else any `.xex`) in `xbox360\<Title>\` with a note to open `default.xex` in Xenia, as Steam ROM Manager only lists `.iso` games and `xbla` folders; a lone `.xex` is filed flat; otherwise a GOD/XBLA folder in `xbox360\xbla\<Title>\`. | `.iso`, lone `.xex` and `xbla` only |
| `xbox` | files | `.iso` flat. | yes |
| `wiiu` | files | `.wua .wux .wud .iso` flat; otherwise the folder holding `code\*.rpx` in `wiiu\<Title>\`. | yes |
| `psvita` | manual | Kept in `psvita\<Title>\` with a note (install in Vita3K or copy `app\<TITLEID>` to `ux0:app`). | no |
| `ps4` | manual | Kept with a note (install the `.pkg` in shadPS4). | no |
| `ps5` | manual | Kept for reference. | no |
| `arcade`, `dos`, `windows`, `scummvm` | folder | Kept exactly as downloaded: these emulators open the archive themselves. | yes |
| other | generic | A lone file is filed as it is. From a folder: every sheet (`.cue .gdi .ccd .mds`) with the tracks beside it, else every file with the extension of the largest ROM (so disc 2 is kept). Files go flat; a game whose tracks are nameless (`track01.bin`, `disc`, `eboot`) or that has two files with one name goes in `<console>\<Title>\`. | yes |

A folder or a file filed by a rule other than generic never replaces what is there: the new one is named `<Title> (2)`.
The generic rule replaces a file of the same name in the console folder.

### Archives

Archives are found by signature, not by extension: zip, 7z, rar, and the parts of a split archive (`.part1.rar`,
`.rar` with `.r00`, `.7z.001`). A rule files the content as it is first. Only when that finds nothing (or the folder
is still packed) is every archive unpacked into `<root>\.dl-rom-torrent\<jobId>\extracted` and the rule run again on
what came out; several archives each get a folder named after them. Strategies never unpack. `.vpk` files are zip files
that are the ROM, so they stay as they are, and so does everything under `--no-extract`. The archives are deleted after a
good install, unless a file of 1 MB or more in them was not filed; a torrent the user already had is never touched.

### PS2 handoff

When a PS2 game finishes, the job records a line for the texture tool:

```
[HANDOFF] platform=ps2 serial=SLUS-21569 title="Shin Megami Tensei - Persona 3" texturecmd=dlps2tex "SLUS-21569"
```

The serial comes from PCSX2's `GameIndex.yaml` (`rom.ps2GameIndexPath`, else auto-detected); the parsed index is
cached in `<data root>\cache\ps2-gamedb.json`.

## To the PS5

`dl rom "Game Name" --platform NAME --to ps5` makes a jailbroken PS5 download the bot's torrent itself, with the
Transmission that runs on it, and then installs or files the game on the console. Only the small `.torrent` passes
through this computer.

**Needs:** the PS5 on and reachable, Transmission running on it (RPC on port 9091, no login), the PS5Tools
PowerShell module 1.9.0 or newer with the console's address saved (`Set-PS5Config`), and the Telegram account.
qBittorrent, a ROM library and Steam are not involved. The source is always the Telegram bot, so `--source rgt`,
`--dest` and `--no-extract` are refused.

`--list` and `--pick` work as usual. The default pick is the best match tagged `[FPKG]` or `[PKG]`, else the usual one.

| `--platform` | Takes | Goes to |
|---|---|---|
| `ps4`, `ps5` | `.pkg` (installed); else `.ffpkg .exfat .ffpfs .ffpfsc` images | the home screen; images to `/data/homebrew` |
| `ps3` | a game folder holding `PS3_GAME`; else `.iso` | `/data/homebrew/PPSA99303/rpcs3/games` |
| `switch` | `.nsp .xci .nsz` (`.nsz` is unpacked to `.nsp` there) | `/data/prosperoeden/roms`, several files in a folder named after the title |
| `ps2` | `.iso .chd .cso .zso` | `/data/PCSX2/games` |
| `psp` | `.iso .cso .chd` | `/data/homebrew/PPSA99131/memstick/PSP/GAME` |
| `gc`, `wii` | `.rvz .iso .gcm .wbfs .ciso .gcz .wia .wad` | `/data/porpoise/games` |

The torrent is added paused to `/data/torrents` and checked before anything is downloaded. It is removed again, and
the command fails with the reason, when:

- the largest file is not one the table takes (an archive, or a PS4/PS5 game folder rather than an installer);
- the console lacks the room: the whole torrent, plus the `.pkg` sizes again, plus 1.6 times the `.nsz` sizes;
- a `.pkg` path cannot be renamed to the characters the installer takes (`A-Z a-z 0-9 . _ -`).

A download the console already has is left exactly as it is, and the command says so.

The job then runs these steps (`dl status <id>`); `dl resume <id>` carries on where it stopped:

1. **downloading:** a console that does not answer is waited for, not counted as a stall, for up to
   `telegramTorrentTimeoutSec`. A download with no new bytes for 10 minutes is stopped and started again, and fails as
   `stalled` after `telegramStallTimeoutSec`.
2. **verifying:** the console checks every byte; missing data is downloaded again (five rounds at most).
3. **installing** or **filing:** nothing already on the console is overwritten.
4. **cleaning up:** the torrent and its download are deleted from the console. This happens only after the install or
   the move succeeded; a failed job keeps the download.

`dl pause` stops the torrent on the console, `dl remove` deletes it with its data; installed and filed games stay.
Both need the console to answer, and refuse while it installs, files or cleans up.

## Pause, resume and remove

`dl pause <id>` stops the worker process and stores the job as `paused`; `dl resume <id>` starts it again. Only a
torrent the job added itself (`state.owned`) is touched: pause stops it in qBittorrent, and resume starts it again
(the PS2 worker starts an owned torrent and the Telegram wait starts an owned stopped one). A torrent qBittorrent
already had is never stopped or removed.

`dl remove <id>` stops the worker, removes the torrent the job added together with its files (they are only staging
data), or, when its entry is already gone, deletes the content path saved on the job if it is strictly inside the
save path, and deletes the job's working folder. The save path itself is shared by every job of the console and is
never deleted. Files already installed stay.

Both refuse while the ROM is being put in place (the `filing` step) or added to Steam (the `steam-sync` step): stopping
those can leave half a game in the library, Steam closed or a Steam Deck stuck in desktop mode. Wait a minute and try
again. A job that owns a torrent also needs qBittorrent to be reachable.

One leftover is possible: when a PS2 install failed, the torrent entry is already gone, so `dl remove` leaves the
downloaded file in the staging folder. `dl clean` then offers it, because no job protects it any more.

## The Telegram account

`Clients/Telegram/` is a user-account MTProto client written in PowerShell on the .NET BCL alone (TL layer 233). The
API id and hash come from the credential store: create an app at https://my.telegram.org, then
`dl credential set telegram` (user name = API id, password = API hash). Login is two steps so an agent can drive it:
`dl telegram login --phone +27...`, then `dl telegram login --code <code>` (add `--password` for two-step
verification). `dl telegram status` exits 2 when nobody is logged in. The session (auth keys, user id) lives in
`<data root>\telegram\session.json`, readable by the current user only; it is the account: never share it.

The bots do not share one layout (`Title [size]`, a multi-line `Title / Size: / Download:` block, a size-less form);
the parser reads all of them. Search is fuzzy; the bot pages long lists (12 per page) and the next page is read only
while no entry holds every word of the query, up to `telegramMaxPages` (`--list` reads them all). Messages are sent
at a human pace (`telegramMinSendGapSec`) and repeated only after a password: a bot that asks for one gets
`telegramBotPassword`, then the query again. A wrong password is reported, never retried. The bots' official chat says
how to get the current password. It is not a login of yours, so it lives in `config.json` and not in the credential
store. A subscription gate or rate limit is reported in the bot's own words. A bot is chosen per console;
`telegramBots` overrides the built-in table, e.g.
`{ "ps4": "PS4_libr_bot" }`.

## Steam and the Steam Deck

Steam ROM Manager (SRM) does the adding; nothing writes a Steam shortcut itself, so running SRM later updates instead
of duplicating. `srm-wrapper` is preferred when on `PATH` (`rom.srmWrapperCmd`), else the built-in driver finds
`srm.exe` (`rom.srmExe`, EmuDeck's `toolsPath`, `PATH`), enables the console's parser when `rom.srmEnableParser` is on,
and follows `rom.srmRestartSteam` (`auto`, `never`, `always`).

SRM cannot write the library from Game Mode: Steam is the session and adding while it runs drops categories. So the
download happens in Game Mode and only the Steam step borrows the desktop for about a minute (`steamos-session-select
plasma`, then back to `gamescope`, also when the sync failed). **Leaving Game Mode closes a running game**: use
`--no-steam` to download without touching the session, then `dl steam-sync` when done playing. When the session will
not switch (or `rom.srmAutoSwitchSession` is false) the sync is queued in `<data root>\srm-queue` and drained by `dl
steam-sync`; with an empty queue it runs one full SRM pass. In Game Mode `dl steam-sync` refuses (status `failed`)
unless it can borrow the desktop, so the queue is never emptied by an add that would lose categories.

The Deck's Desktop Mode autostart entry runs the queue when you arrive on the desktop (only when something is
queued): `bin/dl-install-autostart` installs it (`--remove`, `--status`), `bin/dl-steam-sync-autostart` is the body
(logs to `~/.local/share/dlScripts/sync-steam.log`). It passes `--no-game-mode` so arriving on the desktop never
bounces the Deck back to Game Mode.

## Cleaning up

`dl clean --list` shows, `dl clean` removes: the old working folder `<data root>\rom-work` (where downloads staged before),
leftovers in `<root>\.dl-rom-torrent` (job working folders and torrent staging), the bots' `.torrent` files in `<data root>\telegram\torrents`, the saved `rom-debug.html`
and the caches `cache\ps2-index.json`, `cache\ps2-gamedb.json` and `cache\wii-index.json` (rebuilt on demand). It never touches the working
or staging folder or the `.torrent` of a job that is not completed (running, orphaned or failed and resumable); `--all` also removes finished job records and logs of every
tool, never a running job.

## PS2 archive index

The Redump torrent ships as `Tools/Rom/data/ps2-redump.torrent` (`rom.ps2TorrentPath` overrides it). The file list is
read into `<data root>\cache\ps2-index.json` with the module's own bencode reader, and rebuilt when the cache is
missing or its infohash differs from the torrent's. No Python is involved.

## Configuration (`rom` section, `dl config`)

| Key | Meaning |
|---|---|
| `maxResults` | Options shown by `--list` (10). |
| `vitaBuild` | Default Vita build (`emu`). |
| `steamSync` | Add finished ROMs to Steam (`true`). |
| `srmExe`, `srmWrapperCmd` | Paths to SRM and `srm-wrapper`; blank auto-detects. |
| `srmRestartSteam` | `auto`, `never` or `always` (`auto`). |
| `srmEnableParser` | Enable a disabled SRM parser for the console folder (`true`). |
| `srmDeferInGameMode`, `srmAutoSwitchSession`, `srmReturnToGameMode` | Deck Game Mode behaviour (queue, borrow the desktop, return afterwards). |
| `ps2TorrentEnabled`, `ps2TorrentPath`, `ps2TorrentTimeoutSec` | The PS2 archive source (`true`, bundled, `14400`). |
| `ps2GameIndexPath` | PCSX2 `GameIndex.yaml` for the handoff serial; blank auto-detects. |
| `telegramBots` | Per-console bot overrides (empty). |
| `telegramBotPassword` | What to answer when a bot asks for its password (empty). |
| `telegramFallback` | Retry a failed Repo search on Telegram (`true`). |
| `telegramReplyTimeoutSec`, `telegramMinSendGapSec`, `telegramMaxPages` | Bot conversation pacing (`30`, `3`, `4`). |
| `telegramTorrentTimeoutSec`, `telegramStallTimeoutSec` | Torrent wait limits (`86400`, `3600`). |

The qBittorrent address is the shared `qbittorrent.url` (blank autodetects the Web UI port from qBittorrent's own
settings, then `http://localhost:8080`); qBittorrent has no login here, so no credential is used.

## Dropped from the old dlrom

`--wait`, `--interactive`, `--dry-run` (use `--list`), `--status/--jobs/--resume` (use `dl status/jobs/resume`),
`--verbose/--quiet` (global flags), `--no-torrent`, `--torrent-pick` (use `--source` and `--pick`), the Motrix/AB
Download Manager/aria2c/curl/BITS download backends (one HTTP engine), the Python index builder, the config keys
`romsBase`, `tempDir`, `jobKeepDays`, `abPort`, `abDownloadDir`, `abTimeoutSec`, `motrixRpcUrl`, `qbitHost`,
`qbitUser`, `qbitPass`, `ps2TorrentIndexPath`, `ps2TorrentStaging`, `telegramApiId`, `telegramApiHash`,
`telegramAutoResume`, and the cdromance leftovers.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `Telegram is not set up` | Store the API id and hash: `dl credential set telegram`. |
| `Telegram is not logged in` | `dl telegram login --phone +<number>` then `--code`. |
| `qBittorrent's Web UI is not reachable` | Start qBittorrent and enable Tools > Options > Web UI, or set `qbittorrent.url`. |
| A Telegram job `stalled` | The torrent has no seeds right now; it stays in qBittorrent. `dl resume <id>` waits again. |
| The Repo finds nothing for any title | Its search now leads to a login page (issue #15); the run falls through to the next source. |
| A Vita game will not run | Wrong build: Vita3K takes the zip, a console takes NoNpDrm. Use `--vita`. |
| Steam does not show the game | Run `dl steam-sync`; on a Deck check the queue in `~/.local/share/dlScripts/srm-queue`. |
