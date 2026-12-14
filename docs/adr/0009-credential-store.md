# 0009. Secrets live in a per-user credential store

Status: Accepted, 2026-12-14

## Context

- dlgame read an email and password in plain text from `dlgame/.settings`, inside the repo folder and
  kept out of git only by `.gitignore`.
- dlrom read the Telegram API id and hash from `config.json`, or from environment variables.
- A qBittorrent password, when needed, would have gone into `config.json`.

## Decision

`Core/Credentials.ps1` stores named credentials (a user name and a secret) under
`<config root>/credentials/<name>.json`:

- **Windows**: the secret is encrypted with DPAPI for the current user
  (`ConvertFrom-SecureString`), so the file is useless on another account or machine.
- **Linux**: the file is created with mode `0600`.

`dl credential set <name>` prompts for the values; `Get-DlCredential <name>` returns them, or throws
an error that names the `dl credential set` command to run. Names in use: `appnetica`, `telegram`,
`qbittorrent`.

## Consequences

- No secret is in the repo folder or in `config.json`.
- The appnetica and Telegram values are entered once more at cutover.
