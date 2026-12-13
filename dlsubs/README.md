# dlsubs

Adds subtitles to films that have none, and makes sure they are in sync.

```
dlsubs "D:\Movies"                      every film under the folder that has no English subtitles
dlsubs "D:\Movies\Inception (2010)"     one film
dlsubs "D:\Movies" --check              also verify the subtitles already there, fix bad ones
```

| Flag | Does |
|---|---|
| `--check` | Also verifies existing external subtitles: retimes them in place (original kept as `<name>.orig`), or replaces one that cannot be verified |
| `--force` | Fetches a new subtitle even when the film already has one |
| `--dry-run` | Lists the candidates it would try, writes nothing |
| `--imdb ID` | The film's IMDb id, for an ambiguous name (one video only) |
| `--lang CODE` | Subtitle language, ISO 639-2 (default `eng`) |
| `--json` | Prints only a JSON summary, for scripts and agents |

Exit code 0 when every film ended with subtitles, 1 when any failed, 2 on bad input.

## How it works

1. **Skip what is covered.** A film counts as covered by an embedded subtitle stream in the
   language, or a subtitle file beside it with real dialogue. Release-group advert files
   (`Provided by YTS`) do not count.
2. **Find candidates** on [OpenSubtitles](https://www.opensubtitles.org) through its open
   REST search (no account or key). First by the file's own hash, which finds subtitles
   made for that exact release, then by IMDb id. The IMDb id comes from a hash match, from
   `--imdb`, or from a title search using the name and year in the folder name (the last
   year in the name; a title search that finds only other films gives no id).
   If none of those is confirmed in step 4, [YIFY Subtitles](https://yts-subs.com) is
   tried by IMDb id: it has many newer films the open API lacks.
3. **Rank** them: hash match, then release name (`1080p.BluRay.x264-[YTS.MX]`), frame rate
   and popularity. Multi-CD sets, forced-only, machine-translated subtitles and ones whose
   length does not fit the film are dropped.
4. **Align each candidate to the audio**, best first, until one passes:
   - ffmpeg decodes eight short windows spread over the film, about a quarter of the file.
   - Each 10 ms frame gets a speech score: how loud the centre channel is against the
     sides. Dialogue is mixed to the centre; music and effects are wide.
   - Every window is correlated with the subtitle cues over shifts of up to 150 s and the
     usual frame-rate mismatches (25 vs 23.976 fps PAL speed-up, 24 vs 23.976).
   - The best shift and speed must be confirmed by most windows on their own, from the
     start of the film to the end. A subtitle for another film, or for a different cut,
     fails here.
   - Films with little clear dialogue (engines, music) can match strongly overall yet too
     few of the 3-minute windows confirm it. Then the film is decoded again with 10-minute
     windows (once per film) and judged on those. A wrong film's subtitle never gets there.
   - A final pass re-centres on the first 1.5 s of each cue, where speech starts.
5. **Write** `<video name>.<lang>.srt` (UTF-8), with the timing corrected and adverts
   removed. Nothing is written unless step 4 passed.

## Requirements

- ffmpeg and ffprobe, on `PATH` or bundled with Jellyfin (`%ProgramFiles%\Jellyfin\Server`).
- Internet access to `rest.opensubtitles.org`, `dl.opensubtitles.org`, `yts-subs.com` and `subtitles.yts-subs.com`.

OpenSubtitles limits anonymous downloads (about 200 a day per IP). When it refuses one, dlsubs
stops downloading from it for the rest of the run (searching still works) and carries on
with YIFY Subtitles; films that then fail say so, and a later run (after about 24 hours)
picks them up. The limit is remembered for 24 hours across runs.

## Tests

```powershell
.\dlsubs\tests\Invoke-Tests.ps1          # offline, ~15 s: parsing, ranking, the aligner on synthetic audio
.\dlsubs\tests\Invoke-Tests.ps1 -Live    # also searches OpenSubtitles
```
