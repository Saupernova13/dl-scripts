# Architecture decision records

Each record states one decision: what was wrong before, what replaced it, and what that costs.
Records are never edited after they are accepted; a later record supersedes an earlier one.

| # | Decision |
|---|---|
| [0001](0001-record-architecture-decisions.md) | Record architecture decisions |
| [0002](0002-one-module-in-layers.md) | One PowerShell module in four layers |
| [0003](0003-one-dl-command.md) | One `dl` command, flags derived from function signatures |
| [0004](0004-results-on-stdout-logs-on-stderr.md) | Results on stdout, logs on stderr, one status vocabulary |
| [0005](0005-one-job-store.md) | One job store, one worker entry, one resume command |
| [0006](0006-one-http-engine.md) | One HTTP engine on HttpClient |
| [0007](0007-config-defaults-in-code.md) | Config: defaults in code, the file holds overrides only |
| [0008](0008-destination-resolution.md) | One destination resolver that checks every drive |
| [0009](0009-credential-store.md) | Secrets live in a per-user credential store |
| [0010](0010-powershell-and-dotnet-only.md) | PowerShell and .NET only; C# for hot paths |
| [0011](0011-tests-and-lint.md) | One test runner, shared helpers, PSScriptAnalyzer |
| [0012](0012-list-then-pick.md) | No prompts: `--list` shows candidates, `--pick` chooses one |
| [0013](0013-pause-and-remove.md) | Pause and remove stop the worker process; `paused` is stored |
| [0014](0014-roms-to-the-ps5.md) | `dl rom --to ps5`: the console downloads itself |
