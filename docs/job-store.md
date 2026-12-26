# Job store contract

Background downloads are jobs. Every tool keeps its jobs in one folder with one schema. The sys-mon
watchdog reads this folder to resume workers that died. This file is the contract between the two;
change it only together with the watchdog.

## Where

```
<data root>/jobs/<id>.json    the job
<data root>/jobs/<id>.log     the worker's log
```

The data root is `%LOCALAPPDATA%\dlScripts` on Windows and `$XDG_DATA_HOME/dlScripts` (or
`~/.local/share/dlScripts`) on Linux.

## Schema (version 1)

UTF-8 without a byte order mark. Timestamps are ISO-8601 UTC (`2026-12-14T09:30:00.0000000Z`).

| Field | Type | Meaning |
|---|---|---|
| `schema` | int | Always `1` for this layout |
| `id` | string | 12 lowercase hex characters; also the file name |
| `tool` | string | The command that owns the job (`tv`, `manga`, `comics`, `rom`, ...) |
| `title` | string | What a person would call the download |
| `status` | string | `pending`, `running`, `paused`, `completed` or `failed` |
| `message` | string | The latest human-readable line about the job |
| `pid` | int | The worker's process id; `0` before a worker claims the job and while it is paused |
| `createdAt` | string | When the job was created |
| `startedAt` | string or null | When the current worker started; reset on every resume |
| `updatedAt` | string | The last write (the worker's, or `dl pause` and `dl resume`) |
| `completedAt` | string or null | When the job reached `completed` or `failed` |
| `destination` | string | The folder the files go to |
| `progress` | object | See below |
| `state` | object | The tool's own resume data. Opaque to everything but that tool |

`progress`:

| Field | Type | Meaning |
|---|---|---|
| `unit` | string | `bytes` or `items` |
| `done` | number | Bytes or items finished |
| `total` | number | Bytes or items expected; `0` when unknown |
| `speedBps` | number | Recent bytes per second; `0` for item jobs |
| `etaSec` | number or null | Seconds left, when it can be estimated |
| `current` | string | What the worker is on now |

## Rules

- **One writer.** After creating a job, only its worker writes it. The exceptions are `dl pause`,
  `dl resume` and `dl remove`, which stop the worker first and write only once it is gone. Every write
  replaces the file atomically (write `<id>.json.tmp`, then replace), so a reader never sees half a file.
- **`orphaned` is derived, never stored.** A reader treats a `pending` or `running` job whose `pid`
  is dead as orphaned. A `pid` belongs to the worker only if that process started at or before
  `startedAt` plus 5 seconds; a later start means the id was reused. A job still at `pid` 0 is `pending` for 120 seconds after
  `updatedAt` (the worker is being spawned) and `orphaned` after that: the spawn failed or the PC went down
  before a worker claimed it, and the watchdog resumes it. Readers show the derived value as `effectiveStatus`.
  The watchdog measures from `createdAt` instead. That is harmless: a second worker is refused when it
  claims a job that already has a live one.
- **Paused.** `dl pause` stops the worker process, then stores the job with `status: paused`, `pid` `0`,
  `speedBps` `0`, `etaSec` null and `message` `Paused`. A paused job is its own effective status, never
  `orphaned`. The watchdog ignores statuses it does not know, so it leaves a paused job alone. A worker
  that claims a paused job (it was started just before the pause) returns it untouched. Retention and
  `dl clean` never touch it.
- **Resuming.** Every job is resumable. To resume, run:

  ```
  powershell -NoProfile -ExecutionPolicy Bypass -File <dl-scripts root>\dl.ps1 resume <id>
  pwsh -NoProfile -File <dl-scripts root>/dl.ps1 resume <id>
  ```

  `resume` sets a job that is not completed and has no live worker to `pending` (`pid` `0`, `completedAt`
  null), starts a detached worker and returns at once with status `started`. It does not wait for the
  download. If a worker is already alive, it starts nothing. The detached worker is `dl.ps1 worker <id>`
  (hidden from the help): it claims the job (sets `pid`, `startedAt`, `status: running`), skips finished work
  and appends to `<id>.log`.
- **Retention.** `completed` and `failed` jobs older than `jobs.keepDays` (default 7) are deleted,
  with their logs, when a new job is created. `paused` jobs are never deleted this way.
- **Removing.** `dl remove` stops the worker, deletes the tool's unfinished pieces, then the job's
  `<id>.json`, `<id>.log` and any `<id>.json.tmp`. Finished files stay.

## Other watchdog calls

The watchdog also runs `dl.ps1 episode-folder <release name> --root <library> --json` to file loose episodes. It
relies on `status` (`listed` or `notFound`) and `paths[0]`, so do not change that output silently.
