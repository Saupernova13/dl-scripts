# 0004. Results on stdout, logs on stderr, one status vocabulary

Status: Accepted, 2026-12-14

## Context

Each tool announced success in its own words: `Saved: <path>`, `Added to qBittorrent: <title>`,
`Successfully added torrent to qBittorrent!`, `Successfully added to qBittorrent!`,
`Background job started:`. Agents had to learn a separate "this tool is done when it prints X" rule
per tool, and those rules filled the OpenClaw agent's instruction budget. Logs and results shared
stdout. `--json` existed only for `--status` and `--jobs` of three tools, and dlrom's `--json` printed
its raw job record. Every failure exited 1 except in dlsubs, which used 2 for "not found".

## Decision

Every command returns one result object. The CLI renders it to stdout, as a short summary or, with
`--json`, as one JSON document. Logs and progress go to stderr, coloured only when stderr is a
terminal.

| `status` | Meaning | Exit code |
|---|---|---|
| `saved` | files are on disk (`paths`) | 0 |
| `queued` | handed to qBittorrent (`torrent`, `destination`) | 0 |
| `started` | a background job is running (`jobId`, `destination`) | 0 |
| `listed` | `--list` or `--dry-run`, nothing downloaded (`items`) | 0 |
| `upToDate` | nothing new to fetch (`destination`) | 0 |
| `notFound` | no match | 2 |
| `failed` | an error stopped the command (`error`) | 1 |

Bad arguments exit 3. Every result carries `tool`, `title` and `message`.

## Consequences

- Agents follow one rule for every tool: run with `--json`, wait for exit, read `status`.
- Tests assert on result objects instead of console text.
- Human output is shorter: the summary is the last thing printed, and the detail is on stderr.
