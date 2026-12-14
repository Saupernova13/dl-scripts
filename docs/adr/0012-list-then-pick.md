# 0012. No prompts: `--list` shows candidates, `--pick` chooses one

Status: Accepted, 2026-12-14

## Context

Tools had several overlapping ways to look before downloading, each its own flag:

- `--dry-run` printed what would be downloaded, with different detail per tool.
- `--interactive` printed numbered candidates and stopped at `Read-Host` for a number.
- `--list` (manga, comics) listed what a job would fetch; anime called it `-ListOnly`.
- `--links-only` (rom) printed download links.

A prompt blocks any caller that is not a person at a console: the OpenClaw agent, the watchdog, a
script. Agents could only use the automatic pick, so they could not correct a wrong one.

## Decision

- `--list` resolves everything the download would (search, ranking, destination) and returns a
  `listed` result: numbered candidates, the one that would be chosen marked, the destination, and
  for multi-item downloads the items. Nothing is downloaded.
- `--pick <n>` downloads candidate `n` from the same ranking instead of the top one.
- No command reads from the console. `--dry-run`, `--interactive`, `-ListOnly` and `--links-only`
  are removed.

## Consequences

- People and agents choose the same way: list, then pick by number.
- The ranking must be deterministic for the same query and source state, so a number from `--list`
  picks the same candidate.
