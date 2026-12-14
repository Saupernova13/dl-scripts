# 0003. One `dl` command, flags derived from function signatures

Status: Accepted, 2026-12-14

## Context

Nine commands (`dltv`, `dlmovie`, ...) each had a Windows `.cmd` launcher and a Linux `bin/` script.

- Eight launchers called `_dl-args.cmd`, 267 lines of batch that mapped `--kebab` flags to
  PowerShell parameters. `dlrom.cmd` had its own 358-line parser and repeated its `powershell` line
  eight times.
- Linux used `bin/_dl-launcher.sh` with a separate flag table per tool.
- The two platforms disagreed: `-ImdbId` was passed through on Windows but became a positional on
  Linux. `--list` meant `-ListOnly` for anime, `-List` for manga and `-DryRun` for everything else.
- Help text lived in three places per tool and drifted.
- `--jobs` and `--status` were per tool, although a job id is unique across tools.

## Decision

One command, `dl`, with a subcommand per tool and four shared ones:

```
dl <tool> <query> [--flags]
dl jobs | dl status <id> | dl resume <id> | dl config | dl credential | dl help
```

`dl.cmd` and `bin/dl` are one-line shims that run `dl.ps1` with the raw arguments. PowerShell parses
them, on both platforms, from the command function's own signature: `-DryRun` becomes `--dry-run`,
a `[switch]` is a bare flag, other types take a value (`--dest X` or `--dest=X`), `Position = 0` is
the positional, `ValueFromRemainingArguments` joins unquoted words, `[Alias()]` adds names and
`[ValidateSet()]` limits values. Comment-based help is the help text. `--json`, `--verbose` and
`--quiet` work on every command.

The `dlXXX` commands are removed, not kept as aliases.

## Consequences

- The function signature is the only definition of a flag, so help, Windows and Linux cannot drift.
- One parser, tested once, replaces about 1,000 lines of batch and shell.
- Every caller changes: the OpenClaw agent's instructions, the `media-download` skill, the sys-mon
  watchdog and the docs move to `dl <tool>` in the same pull request that moves each tool.
