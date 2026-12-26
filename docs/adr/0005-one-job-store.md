# 0005. One job store, one worker entry, one resume command

Status: Accepted, 2026-12-14

## Context

Four tools ran background jobs, each with its own store: `dltv\jobs`, `dlmanga\jobs`,
`dlcomics\jobs` and `jobs\rom`. Three were renamed copies of one file; dlrom's was a fourth design
with its own copy of the detached-process starter.

- They disagreed on when a job counts as failed, on the key for an unknown job's id (`id` or
  `jobId`), on log tail length, and on file encoding (dlrom wrote a byte order mark).
- Only dlrom noticed a reused process id.
- Readers wrote `orphaned` back into job files, so two processes could write one file.
- Each tool had its own worker flag (`-JobFile`) and resume script. The sys-mon watchdog kept a
  `Source` enum and a per-tool script map, and needed a release for every new tool (sys-mon #549).

## Decision

One store, `<data root>/jobs/<id>.json` and `<id>.log`, with one versioned schema documented in
[`../job-store.md`](../job-store.md). Tool-specific resume data lives under `state`; progress has one
shape (`unit`, `done`, `total`, `speedBps`, `etaSec`, `current`).

- Only the worker writes a job once it exists, and each write is atomic.
- `orphaned` is derived on read from a dead or reused `pid`, never stored.
- One detached-worker starter in Core, used by every tool.
- One worker entry: `dl resume <id>` looks up the job's `tool` in the command registry and runs its
  worker. Workers skip finished work, so a resume is always safe. (Changed by
  [0013](0013-pause-and-remove.md): the entry is now the hidden `dl worker <id>`, and `dl resume <id>` starts it
  detached.)
- The watchdog reads one folder and resumes any job with one command, with no list of tools.

## Consequences

- A new background tool needs no watchdog change.
- `dl jobs` and `dl status` cover every tool.
- The watchdog changes in sys-mon. Job files in the old folders are not converted: jobs running at
  cutover finish under the old code or are restarted with `dl`.
