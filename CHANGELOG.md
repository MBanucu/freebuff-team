# Changelog

## [0.1.0] - 2026-12-03

The first cut: a loop, four roles, and GitHub as the whole coordination layer.

### Added

- `fb-team tick`, `run`, `status`, `board`, `brief`, `init`, `pause`, `resume`
  and `help`, shipped as one bash file built from `src/`.
- Queue labels (`fb:ready`, `fb:changes`, `fb:review`, `fb:approved`,
  `fb:blocked`), per-role claim labels and the `fb-team:v1` comment marker with
  an `until` lease.
- The four role charters in `roles/`, rendered into a brief with a generated
  reporting contract (result file, marker, safety rules).
- `ask` and `send`: one session for a request with no issue behind it (no
  claim, no label, nothing to release), and a follow-up typed into a live
  session through the supervisor.
- `tools/board.py`: the read-only text/JSON/Markdown view over the queues and
  leases, also usable from a snapshot file.
- `VISION.md`, `docs/protocol.md` and `docs/operations.md`.
- A deviceless suite (`brief`, `tick`, `guards`, `board`) over a file-backed fake
  `gh` and a fake supervisor, and CI that runs it.

### Changed

- `init` creates only the label set: there is no "Team log" issue. GitHub is
  the communication platform, so the tasks are the issues and no object exists
  just to be commented into. `pause` and `resume` are local, silent state.
- A planning round has no GitHub object to claim, so its claim is the one local
  lease (`.team/planner.lease`, expiring like a marker) beside `PAUSED`; a
  second tick cannot start a second planner, and a failed launch removes it.
- `brief planner plan` previews that round's brief, which keeps the charter's
  planner wording checkable.

### Removed

- The `fb:log` label and the `Team log` issue `init` used to create.
