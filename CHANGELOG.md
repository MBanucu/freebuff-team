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
- `tools/board.py`: the read-only text/JSON/Markdown view over the queues and
  leases, also usable from a snapshot file.
- `VISION.md`, `docs/protocol.md` and `docs/operations.md`.
- A deviceless suite (`brief`, `tick`, `guards`, `board`) over a file-backed fake
  `gh` and a fake supervisor, and CI that runs it.
