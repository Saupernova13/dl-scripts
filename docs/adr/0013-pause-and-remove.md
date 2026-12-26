# 0013. Pause and remove stop the worker process

Status: Accepted, 2026-12-26

## Context

A download that is running cannot be stopped without finding its process by hand, and a job that is
killed that way is left `running` until it is seen as orphaned. People also need to drop a download they
no longer want, and the unfinished files it leaves behind. Torrents (movie, tv, anime, game) are in the
same position: qBittorrent owns them and there is no job.

## Decision

- `dl pause`, `dl resume` and `dl remove` work on every download `dl` starts, and on any torrent in
  qBittorrent. A query is an id or words of the name; with several matches nothing is changed and the
  matches are listed with their ids.
- A job is paused by **stopping its worker process**, not by asking it to stop. Every job already survives a
  dead worker (ADR 0005), so no worker needs pause code. The process tree is killed (7-Zip and ffmpeg
  children included) and the job is written only after the worker is gone, so one process writes the file.
- **Identity by command line.** A process is stopped only if its command line contains the job id. A
  worker can run inside someone's terminal and a pid can be reused: a shell or a stranger must never die.
- `paused` is a **stored** status, unlike `orphaned`. The sys-mon watchdog ignores statuses it does not
  know, so it leaves a paused job alone. Retention and `dl clean` never touch it.
- `dl resume` **always detaches**. It sets the job pending and starts a background worker, then returns
  `started`. Running a worker in the foreground is now the hidden `dl worker <id>`, which `Start-DlJob`
  uses. The watchdog's `dl.ps1 resume <id>` keeps working.
- The pending grace of 120 seconds runs from `updatedAt`, so a job resumed long after it was created is
  `pending`, not `orphaned`, while its worker starts.
- Each tool registers a **control function** (`-Control`) with three actions: `check` (before the worker
  is stopped; may refuse), `pause` and `remove` (after it is gone). `remove` deletes the unfinished pieces
  only. **Finished files always stay.** Only `dl remove --files` on a torrent, by id, deletes finished files.

## Consequences

- A tool that registers no control function still pauses and removes: only its job record changes.
- The `rom` tool refuses while it files the game or runs its Steam step, because killing those can leave half a game
  in the library or Steam closed.
- `dl resume` no longer waits for the download. Callers that waited on it now poll `dl status`.
- A pause in the seconds before a new worker claims its job is safe: the worker returns a paused job
  untouched. A pause in the instant between that worker reading the job and saving its claim can be lost.
- Removing a torrent deletes only files that are partly downloaded. A file at 0% can be data qBittorrent
  has not checked yet, so it is never deleted.
