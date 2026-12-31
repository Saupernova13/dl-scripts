# 0011. One test runner, shared helpers, PSScriptAnalyzer

Status: Accepted, 2026-12-14

## Context

- Six tools had their own copy of the Pester runner, with different switches.
- Thirteen test files stubbed `Write-Log` themselves and seven had their own fixture reader.
- anime, game and movie had no tests at all. The drive resolver, the detached-process starter and
  dlrom's downloaders had none either.
- Scripts were dot-sourced into tests, so a scriptblock closure could not see the script's functions
  under Pester although it could in production.
- There was no linter.

## Decision

- **One runner**: `tests/Invoke-Tests.ps1 [-Path <area>] [-Live]`. Offline by default; suites that
  touch the network are tagged `Live` and run only with `-Live`.
- **Shared helpers**: `tests/TestHelpers.psm1` loads fixtures, fakes HTTP responses and makes a temp
  data root.
- **Layout**: tests mirror `src` (`tests/Core`, `tests/Clients`, `tests/Tools`, `tests/Cli`) and import
  the real module, reaching private functions with `InModuleScope`.
- **Coverage rule**: every client has parsing tests against saved fixtures; every command has
  tests of its flow through the real code, with only the edges in `tests/EdgeFunctions.psd1` and HTTP
  faked; every Core component has unit tests.
- **Architecture test**: `tests/Architecture.Tests.ps1` fails on a call that breaks the layer rule.
- **Lint**: `tests/Invoke-Lint.ps1` runs PSScriptAnalyzer with `PSScriptAnalyzerSettings.psd1`. A
  change must leave no findings.
- **On this machine**: run the area you changed, one run at a time. Never the whole suite in the
  background or two runs at once.

## Consequences

- Tests exercise the code as it runs in production: module scope, real closures.
- The linter needs `Install-Module PSScriptAnalyzer -Scope CurrentUser` once.
