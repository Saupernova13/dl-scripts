# dlmanga

Download a manga, manhwa or manhua. Two sources, chosen for you:

- **nyaa.si** for volume torrents (English-translated literature category), handed to
  qBittorrent.
- **Weeb Central** for chapters, downloaded in a background job. Each chapter becomes one
  `.cbz` with a `ComicInfo.xml`, so Kavita and other readers pick up the series, number,
  author, genres, summary and reading direction. Page images are held in memory and only
  the finished `.cbz` is written (to a `.part` file first, then renamed).

```
dlmanga "Berserk"
dlmanga "Omniscient Reader" --from 300
dlmanga "One Piece" --volumes
dlmanga "Solo Leveling" --list
dlmanga --status a3f9c21b8e04
```

| Flag | Effect |
|---|---|
| `--chapters` | Force Weeb Central chapters (needs a Weeb Central match) |
| `--volumes` | Force a nyaa.si volume torrent (needs a torrent with comic files and at least one seeder) |
| `--from N`, `--to N` | Chapter range; implies `--chapters`. Specials are skipped when a range is given |
| `--shelf manga\|manhwa\|webtoons` | Override the shelf |
| `--list` | Show the Weeb Central match and the top nyaa.si candidates; download nothing |
| `--dry-run` | Decide and print what would happen; no qBittorrent request, no job, no folder |
| `--dest PATH` | Override the library root |
| `--qbit-host URL` | qBittorrent Web UI (default `http://localhost:8080`, no login) |
| `--status ID`, `--jobs`, `--json` | Inspect chapter jobs; `--json` prints only the record |

## How it decides

1. **Weeb Central match.** The search text is compared with the result titles after
   lowercasing and stripping punctuation: an exact match wins, otherwise the first result
   that contains every query word. No match is fine for volumes.
2. **Shelf.** `--shelf` wins. Otherwise Weeb Central type `Manga` goes on the `Manga` shelf;
   `Manhwa` on `Manhwa`; `Manhua` and anything else (OEL) on `Webtoons`. With no match the shelf
   is `Manga`.
3. **Mode.** `--chapters`, `--from` or `--to` mean chapters. `--volumes` means torrent.
   Otherwise: a Manhwa or Webtoons series with a Weeb Central match downloads as chapters; anything
   else takes the best nyaa.si torrent with at least `minSeeds` seeders; failing that, the
   chapters. If neither source has it, the run exits 1.

The nyaa.si pick keeps rows whose title has every query word and is not a light novel,
audiobook or epub. The top three by score (seeders, +1000 for a volume-range pack or a
`Complete`/`Omnibus` set, +200 for `(Digital)`) get their file list read, and only torrents
whose files are mostly `.cbz .cbr .zip .7z .rar` or images are kept.

## Where files go

The root comes from the drive-registry media type `manga` (`Manga` on the media drive),
falling back to `manga.destination`.

```
<root>\<Shelf>\<Series>\<Series> Ch.001.cbz          chapters
<root>\<Shelf>\<Series>\Specials\<Series> - <label>.cbz
<root>\<Shelf>\<Series>\<torrent's own folder>       volume torrents
```

`<Shelf>` is `Manga`, `Manhwa` or `Webtoons`; `<Series>` is the Weeb Central title (or your query when
there is no match). Chapter numbers are zero-padded to three digits and keep decimals
(`Ch.010.5`). Re-running the same command skips chapters whose `.cbz` exists and prints that
the series is up to date when nothing is left, so it doubles as an update command.

## Jobs

The worker is `Add-Manga.ps1 -JobFile <path>`, started detached like `dltv`'s KissKH worker.
State and log live in `<data root>\dlmanga\jobs\<id>.json` and `<id>.log`
(`%LOCALAPPDATA%\dlScripts` on Windows). Status values: `pending`, `running`, `completed`,
`failed` (nothing saved and something failed), `orphaned` (the worker pid is gone). Every
record carries `id`, `status`, `title`, `message`, `pid`, `createdAt`, `startedAt`,
`lastUpdate` (updated after every chapter), `completedAt`, `jobFile` and `logFile`, plus
`done`, `total`, `failed` (chapter labels), `current` and `doneBytes`. Running the worker
again with the same `-JobFile` resumes. Finished jobs are deleted after 7 days.

A chapter with any page that cannot be fetched (3 tries, 2 s then 4 s apart) is recorded in
`failed` and nothing is written for it; the job carries on with the next chapter.

## Config

`manga` section of `%LOCALAPPDATA%\dlScripts\config.json`:

| Key | Default | |
|---|---|---|
| `destination` | `~/Manga` | used when `useDriveMetadata` is off or the registry is down |
| `useDriveMetadata` | `true` | ask drive-registry for the `manga` drive |
| `qbitHost` | `http://localhost:8080` | |
| `minSeeds` | `5` | auto mode prefers a torrent only at or above this |
| `chapterDelayMs` | `500` | pause between chapters |

## Tests

```powershell
.\dlmanga\tests\Invoke-Tests.ps1     # offline, ~3s
```

Fixtures in `tests/fixtures/` are captures of the real pages (the chapter list is trimmed to
a few entries, with `Chapter 100.5` and `Side Story` added by hand to cover decimals and
specials). If a site changes its markup, recapture the fixture and fix the parser.
