# 0006. One HTTP engine on HttpClient

Status: Accepted, 2026-12-14

## Context

- Eight wrappers fetched pages, with six User-Agent strings. TLS 1.2 was forced in two tools only.
- Four retry loops used different counts and delays, and curl was called with four different flag
  sets (`--retry` 2, 3 or 5).
- dltv and dlbook shelled out to curl; dltv did so to avoid console code page decoding and a JSON
  body served as `image/png`.
- dlrom chose at run time between Motrix, AB Download Manager, aria2c, curl, BITS and WebClient,
  falling through tiers on failure. Motrix, AB Download Manager and aria2c are third-party
  downloaders, which this repo does not use, and AB Download Manager is no longer installed.
- Remote size was probed by four functions.

## Decision

One engine in `Core/Http.ps1` on `System.Net.Http.HttpClient`, which both PowerShell runtimes ship:

- `New-DlHttpSession`: a client with its own cookies and headers. A default session serves
  cookie-free calls.
- `Invoke-DlHttp`: GET or POST returning text (decoded as UTF-8 from bytes, whatever the
  `Content-Type`), JSON or bytes.
- `Resolve-DlRedirect`: one hop without following it.
- `Save-DlHttpFile`: streams to `<file>.part`, resumes with `Range`, aborts a read that stalls,
  reports progress through a scriptblock, checks the length and renames only when complete.
- One User-Agent constant, TLS 1.2 and later enabled once at import, and one retry policy:
  exponential backoff on network errors, 429 and 5xx, honouring `Retry-After`.

The downloader tiers, curl calls and size probes are deleted.

## Consequences

- One download path, tested once, with the same resume and retry behaviour everywhere.
- curl, aria2c and the download managers are no longer needed.
- A file downloads over one connection. If a host is slow per connection, ranged parallel segments
  can be added to `Save-DlHttpFile` later, in one place.
