# 0001. Record architecture decisions

Status: Accepted, 2026-12-14

## Context

dl-scripts grew one tool at a time. Each new tool copied the previous one's scripts and renamed the
functions, so the repo held several versions of the same logic that had drifted apart. Nothing
recorded why a tool worked the way it did, so the next tool copied the drift too.

## Decision

Every structural decision is written down as a numbered record in `docs/adr/`, in this format:
context, decision, consequences. A record is not edited once accepted. A change of mind is a new
record that supersedes the old one, and the old one's status says so.

`docs/architecture.md` describes the system as it is now and links to the records that explain it.

## Consequences

- A reviewer can reject a change that contradicts a record without restating the argument.
- Replacing a design means writing down what was wrong with it, which is the point.
