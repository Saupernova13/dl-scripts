# dlbook

Search Library Genesis for a book, download the best file, check its MD5 and file it
into the book library. It downloads in the foreground (books are small) and prints
`Saved: <path>` when done.

Source: Library Genesis, chosen from FMHY's Reading page. Anna's Archive and Z-Library
need a membership or login for automated downloads; Library Genesis needs neither.

```
dlbook "Gods and Generals Shaara"
dlbook "Stewart Calculus Early Transcendentals" --dry-run
dlbook "Dune" "E:\Books"
```

| Flag | Effect |
|---|---|
| `--dry-run`, `--list` | List the best matches and the target path; download nothing |
| `--interactive` | Pick from the list instead of auto-selecting |
| `--max-results N` | How many matches to list |
| `--dest PATH` | Override the library root |

## Where files go

The root comes from the drive-registry media type `book` (a `Books` folder on the big media
HDD), falling back to `book.destination`. Files are filed as:

```
<root>\Novels\<Author>\<Title> - <Author> (<Year>).<ext>      fiction
<root>\Textbooks\<Author>\<Title> - <Author> (<Year>).<ext>   non-fiction
```

Kavita serves the shelves (one library each for `Novels` and `Textbooks`) and ignores files loose in a
library root, hence the author folders. Its folder watching picks up a new book within a minute or so.

A book already on the shelf is not downloaded again.

## Config

`%LOCALAPPDATA%\dlScripts\config.json`, section `book`: `destination`, `useDriveMetadata`,
`mirrors` (tried in order), `language`, `novelFormats` and `textbookFormats` (in order of
preference), `maxResults`.

## When it breaks

- Every mirror fails: a domain moved. Edit `book.mirrors`.
- Nothing parses or everything is empty: the page markup changed. Refresh the fixtures in
  `tests/fixtures/` and fix `ConvertFrom-LibGenSearch` in `LibGen.ps1`.

## Tests

```powershell
.\dlbook\tests\Invoke-Tests.ps1          # offline
.\dlbook\tests\Invoke-Tests.ps1 -Live -Only   # hits libgen.la, no full download
```
