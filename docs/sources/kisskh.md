# KissKH upkeep

`dl tv` reaches KissKH for Asian drama (`--asian`) and as the fallback when the best torrent is weak.
Everything KissKH-specific is in `src/DlScripts/Clients/KissKH.ps1` (search, drama and episode lookup,
the signed stream request, subtitle tracks) and `src/DlScripts/Clients/KissKHSubtitle.ps1`
(subtitle decryption). Every value the request signing depends on sits in the constants block at the
top of `KissKH.ps1`, between `# --- Site constants` and `# --- end of site constants`. Which drama
matches a title, which episodes to take and where files go are the tv tool's
(`src/DlScripts/Tools/Tv/`); streams are saved by `Core/Hls.ps1` and `Core/HlsDownload.ps1` on the
module's one HTTP engine.

## When KissKH stops working

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| Search fails or times out | Domain moved | Set `tv.kisskhBaseUrl` in the config to the current mirror |
| Search works, every episode fails or is "not released yet" | Site bumped its app version or GUIDs | Refresh the constants from the site's JS (below) |
| Video downloads, subtitles stay base64 | Subtitle keys rotated | Refresh `KISSKH_SUB_KEYS` |

Where the constants come from, in the site's own scripts:

- **kkey cipher** (`KISSKH_KKEY_KEY_WORDS`, `KISSKH_KKEY_IV_WORDS`, the `mg3c3b04ba` marker): `common.js`,
  the obfuscated function the player calls as `cryptoService.key(...)`.
- **App version, platform version, video and subtitle GUIDs** (`KISSKH_APP_VER`, `KISSKH_PLATFORM_VER`,
  `KISSKH_GUID_VIDEO`, `KISSKH_GUID_SUB`): the player chunk, as `this.appVer`, `this.platformVer`,
  `this.viGuid` and `this.subGuid`.
- **Subtitle keys** (`KISSKH_SUB_KEYS`): `.txt` in `scripts.js` (`a1`); `.txt1` and the rest in the packed
  `scripts.<hash>.js` (`a2`, `a3`).

A stale constant makes the stream and subtitle routes answer with an empty or error body.

## Checking it

```
powershell -NoProfile -File tests/Invoke-Tests.ps1 -Path tests/Clients/KissKH.Tests.ps1
powershell -NoProfile -File tests/Invoke-Tests.ps1 -Path tests/Clients/KissKH.Live.Tests.ps1 -Live
```

The offline file pins the kkey signing and the subtitle decryption with known answers and runs
against captures of the real API in `tests/fixtures/kisskh/`. The live file checks search, the
episode list, the signed stream request and the subtitle request against the site; run it whenever
KissKH downloads start failing. For an end-to-end check, `dl tv "<a short drama>" --asian --episodes 1`
downloads one episode.

## How the downloads work

- The signed stream URL is tied to the IP, so the worker asks for it just before each episode.
- An HLS (`.m3u8`) stream is saved as `.ts` and remuxed to `.mp4` by ffmpeg when `Core/Process.ps1` finds
  it, otherwise kept as `.ts`. KissKH usually serves HLS as byte ranges of one or two whole files; those
  files are downloaded once each, resumably, then joined, not fetched range by range. Anything else is
  fetched segment by segment (AES-128 segments decrypted) and restarts from zero if interrupted.
- A direct file is saved through a `.part` file and resumes with a Range request.
- `tv.kisskhMaxEpisodeGB` stops a runaway episode: its partial output is deleted and the episode is
  recorded as failed.
- Subtitles for `tv.kisskhSubLangs` are written beside the video as `<Title> S01E<NN>.<lang>.srt`.
- Fractional episode numbers (16.1) are recaps and specials and are skipped.
