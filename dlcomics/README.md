# dlcomics

Download a Western comic book from [GetComics](https://getcomics.org) into a Kavita "Comic"
library. A background job streams each file to disk (never held in memory), resumes a
dropped connection from the `.part` file, and unpacks zip packs.

```
dlcomics "Watchmen"
dlcomics "Batman Hush" --all
dlcomics "Saga" --list
dlcomics https://getcomics.org/dc/watchmen-collection-1986-2013/
dlcomics --status a3f9c21b8e04
```

| Flag | Effect |
|---|---|
| `--all` | Every post of the matched series, oldest first, instead of the single best post |
| `--list`, `--dry-run` | Show the ranked matches, the pick and the files it would download; start nothing |
| `--dest PATH` | Override the library root |
| `--status ID`, `--jobs`, `--json` | Inspect download jobs; `--json` prints only the record |

## How it decides

1. **Search.** `https://getcomics.org/?s=<query>`, up to 3 pages of 12 results (newest first,
   not by relevance).
2. **Candidates.** A result counts only when every query word is in its title (lowercased,
   punctuation stripped).
3. **Score.** +100 when the series name (the title cut at `#`, ` Vol.`, ` Book N` or ` (`)
   equals the query; +50 for a collected edition (`Complete`, `Collection`, `Omnibus`,
   `Compendium`, `Absolute`, `Deluxe`, `TPB`, `Library Edition`) or an issue/volume range; -200
   for `Fan-Made`. Ties go to the earlier search result.
4. **Pick.** The best candidate whose post has a usable download; the top 3 are tried.
   A getcomics.org post URL skips the search.

A post offers either one **DOWNLOAD NOW** file (often a `.zip` of issues) or a list of volumes;
for a list the PIXELDRAIN link of each volume is used (or "Link 1", the main server, when a volume has no pixeldrain mirror). A post with only other hosts
reports `No direct download on <url> (external hosts only)`.

## Where files go

The root comes from the drive-registry media type `comic` (`Comics` on the media drive), falling
back to `comics.destination` in `%LOCALAPPDATA%\dlScripts\config.json`.

```
<root>\<Series>\<file>.cbz / .cbr / .cb7 / .pdf
```

A `.zip` is unpacked: its comic files go flat into the series folder and the zip is deleted. A
zip holding only images is renamed `.cbz`. `.rar` and `.7z` packs are kept as downloaded with a
warning.

## Jobs

`dlcomics --status <id> --json` prints the same progress fields as `dltv` (`progress`,
`doneBytes`, `totalBytes`, `dlspeed`, `eta`) plus `filesDone` and `filesTotal`. A job is
`completed` only when every file is saved. Jobs live in `<data root>\dlcomics\jobs\<id>.json`
with the worker's log beside them; an orphaned job is resumed by running
`dlcomics\Add-Comic.ps1 -JobFile <job json>`.

## Tests

```powershell
.\dlcomics\tests\Invoke-Tests.ps1     # offline, ~3s (fixtures from getcomics.org and pixeldrain)
```
