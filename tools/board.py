#!/usr/bin/env python3
"""Render the team board: the queues, the leases in flight and what is blocked.

This is the read-only half of `fb-team`. Bash owns the mutations (claim,
release, dispatch); this file is a join over four `gh --json` reads, which is
what a JSON parser is for and what bash is worst at.

  board.py --format text|json|markdown [--input SNAPSHOT]
  board.py --format json > snapshot.json      # same shape `--input` reads

`--input` takes a snapshot instead of asking GitHub, so the suite and a person
reviewing a change can render the same board without a network.

Besides the GitHub snapshot, the board reads one local file: `.team/loop.json`,
the report the last tick left about itself. It is a read of a report, not a
second source of truth for the queues.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROLES = ("planner", "builder", "reviewer", "integrator")

# role, label, kind, what a task in this queue is waiting for
QUEUES = (
    ("builder", "fb:ready", "issue", "ready for a builder"),
    ("builder", "fb:changes", "pr", "review asked for changes"),
    ("reviewer", "fb:review", "pr", "waiting for a reviewer"),
    ("integrator", "fb:approved", "pr", "approved, waiting to merge"),
)

# The environment the tick reads for its per-role model (#15, #36). The board
# resolves it the same way, last match winning, and invents nothing: a role
# with no entry reads `-` rather than the client's default name.
MODELS_ENV = "FB_TEAM_MODELS"

# The tick's per-role launch spacing (#29), read here so an empty queue has a
# reason: the reviewer waits 1800 s unless FB_TEAM_GAPS says otherwise (#38).
GAPS_ENV = "FB_TEAM_GAPS"
DEFAULT_GAPS = {"reviewer": 1800}

WIP_LABEL = "fb:wip:{}"
BLOCKED_LABEL = "fb:blocked"
MARKER = re.compile(r"<!--\s*fb-team:v1\s+(?P<fields>[^>]*?)\s*-->")
# The tick's blocked comment carries `Blocked: <reason>` under its marker: the
# code is the machine-readable half, the sentence below it is for a person.
BLOCKED = re.compile(r"^Blocked:\s+(?P<reason>\S+)", re.MULTILINE)


def names(item: dict) -> list[str]:
    """The label names of a gh `--json labels` item."""
    out = []
    for label in item.get("labels") or []:
        name = label.get("name") if isinstance(label, dict) else label
        if name:
            out.append(name)
    return out


def parse_markers(bodies: list[str]) -> dict[str, dict[str, str]]:
    """The newest marker per role, as a field map.

    A marker is `<!-- fb-team:v1 kind=claim role=builder object=issue/12 ... -->`.
    Only the marker this tool wrote counts: a comment an agent writes by hand
    without one is prose, and a lease cannot be read out of prose.
    """
    found: dict[str, dict[str, str]] = {}
    for body in bodies:
        for match in MARKER.finditer(body or ""):
            fields: dict[str, str] = {}
            for token in match.group("fields").split():
                key, sep, value = token.partition("=")
                if sep:
                    fields[key] = value
            role = fields.get("role")
            if role in ROLES:
                found[role] = fields
    return found


def blocked_reason(bodies: list[str]) -> str:
    """The reason code from the newest `Blocked:` line, or "".

    Only a comment the tick wrote carries one; a task a person blocked by hand
    has a label and no reason, which reads as blocked with no explanation
    rather than inventing one.
    """
    reason = ""
    for body in bodies:
        for match in BLOCKED.finditer(body or ""):
            reason = match.group("reason")
    return reason


def gh_json(gh: str, *args: str):
    try:
        done = subprocess.run(
            [gh, *args], check=True, capture_output=True, text=True
        )
    except FileNotFoundError:
        raise SystemExit(f"board: {gh} is not installed")
    except subprocess.CalledProcessError as exc:
        detail = (exc.stderr or "").strip().splitlines()
        why = detail[0] if detail else f"exit {exc.returncode}"
        raise SystemExit(f"board: gh {' '.join(args)} failed: {why}")
    text = done.stdout.strip()
    return json.loads(text) if text else None


def snapshot_from_gh(gh: str, limit: int) -> dict:
    """The four reads a board needs, plus the comments of every claimed task."""
    repo = (gh_json(gh, "repo", "view", "--json", "nameWithOwner") or {}).get(
        "nameWithOwner", ""
    )
    issues = gh_json(
        gh,
        "issue",
        "list",
        "--state",
        "open",
        "--limit",
        str(limit),
        "--json",
        "number,title,url,labels,updatedAt,createdAt",
    ) or []
    prs = gh_json(
        gh,
        "pr",
        "list",
        "--state",
        "open",
        "--limit",
        str(limit),
        "--json",
        "number,title,url,labels,updatedAt,createdAt,isDraft",
    ) or []

    groups = {"issue": issues, "pr": prs}
    # A claimed task's comments carry its lease; a blocked task's carry the
    # reason, which is the row a person is looking for.
    wip_labels = {WIP_LABEL.format(role) for role in ROLES}
    wanted: list[tuple[str, int]] = []
    for kind in ("issue", "pr"):
        for item in groups[kind]:
            if wip_labels & set(names(item)) or BLOCKED_LABEL in names(item):
                wanted.append((kind, item["number"]))

    comments: dict[str, list[str]] = {}
    for kind, number in wanted:
        sub = "issue" if kind == "issue" else "pr"
        payload = gh_json(gh, sub, "view", str(number), "--json", "comments") or {}
        comments[f"{kind}:{number}"] = [
            comment.get("body", "") for comment in payload.get("comments", [])
        ]

    return {"repo": repo, "issues": issues, "prs": prs, "comments": comments}


def read_loop(team_dir: Path) -> dict | None:
    """The loop's own report, or None when it has not written one.

    `.team/loop.json` is a report, not a decision: an absent file means no
    loop has ticked here, and an unreadable one is treated the same way — the
    next tick replaces it anyway.
    """
    path = team_dir / "loop.json"
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    return payload if isinstance(payload, dict) else None


def load_snapshot(path: Path) -> dict:
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
    except OSError as exc:
        raise SystemExit(f"board: cannot read {path}: {exc}")
    except json.JSONDecodeError as exc:
        raise SystemExit(f"board: {path} is not JSON: {exc}")
    if not isinstance(payload, dict):
        raise SystemExit(f"board: {path} must hold a JSON object")
    payload.setdefault("repo", "")
    payload.setdefault("issues", [])
    payload.setdefault("prs", [])
    payload.setdefault("comments", {})
    return payload


def role_models(spec: str) -> list[dict]:
    """The per-role model the environment names, one row per role (#36).

    `FB_TEAM_MODELS` is `ROLE:NAME` pairs separated by commas or whitespace,
    last match winning, exactly as the tick parses `--model`. A role with no
    entry keeps whatever the client uses, which this tool cannot name, so it
    reads `null`.
    """
    wanted: dict[str, str] = {}
    for pair in spec.replace(",", " ").split():
        if ":" not in pair:
            continue
        role, name = pair.split(":", 1)
        if role in ROLES and name:
            wanted[role] = name
    return [{"role": role, "model": wanted.get(role)} for role in ROLES]


def role_gaps(team_dir: Path, spec: str, now: int) -> list[dict]:
    """The roles still inside their dispatch gap, with the wait left (#38).

    `.team/last-dispatch-ROLE` is the epoch the tick wrote; a missing or
    unreadable file is not a row, and a role with no gap is not a row either.
    """
    wanted: dict[str, int] = dict(DEFAULT_GAPS)
    for pair in spec.replace(",", " ").split():
        if "=" not in pair:
            continue
        role, secs = pair.split("=", 1)
        if role not in ROLES or not secs.isdigit():
            continue
        wanted[role] = int(secs)
    rows = []
    for role in ROLES:
        gap = wanted.get(role, 0)
        if gap <= 0:
            continue
        try:
            last = int((team_dir / f"last-dispatch-{role}").read_text().split()[0])
        except (OSError, ValueError, IndexError):
            continue
        left = last + gap - now
        if left > 0:
            rows.append(
                {"role": role, "wait_seconds": left, "gap_seconds": gap}
            )
    return rows


def build(
    snapshot: dict,
    now: int,
    paused: bool,
    loop: dict | None = None,
    models: list[dict] | None = None,
    gaps: list[dict] | None = None,
) -> dict:
    groups = {
        "issue": snapshot.get("issues") or [],
        "pr": snapshot.get("prs") or [],
    }
    comments = snapshot.get("comments") or {}

    queues = []
    for role, label, kind, meaning in QUEUES:
        # Oldest first, the same rule the tick uses to pick: createdAt
        # ascending, then number, so `oldest=` is the object the next tick
        # takes. A board that sorts by number and a queue that serves anything
        # else is a board a person cannot trust.
        hits = sorted(
            (item for item in groups[kind] if label in names(item)),
            key=lambda item: (item.get("createdAt") or "", item.get("number") or 0),
        )
        queues.append(
            {
                "role": role,
                "label": label,
                "kind": kind,
                "meaning": meaning,
                "count": len(hits),
                "oldest": hits[0].get("number") if hits else None,
                "oldest_title": hits[0].get("title", "") if hits else "",
            }
        )

    wip = []
    for role in ROLES:
        label = WIP_LABEL.format(role)
        for kind in ("issue", "pr"):
            for item in groups[kind]:
                if label not in names(item):
                    continue
                fields = parse_markers(
                    comments.get(f"{kind}:{item['number']}", [])
                ).get(role, {})
                until = fields.get("until", "")
                remaining = None
                if until.isdigit():
                    remaining = max(0, (int(until) - now) // 60)
                wip.append(
                    {
                        "role": role,
                        "kind": kind,
                        "number": item.get("number"),
                        "title": item.get("title", ""),
                        "url": item.get("url", ""),
                        "agent": fields.get("agent", ""),
                        "until": int(until) if until.isdigit() else None,
                        "remaining_minutes": remaining,
                        "queue": fields.get("queue", ""),
                    }
                )
    # An expired lease is the row most worth looking at, so it leads.
    wip.sort(
        key=lambda row: (
            row["remaining_minutes"] is None,
            row["remaining_minutes"] if row["remaining_minutes"] is not None else 0,
        )
    )

    # `fb:blocked` is a protocol label on an issue *or* a pull request, so both
    # are scanned and the row says which it is (#2).
    blocked = [
        {
            "kind": kind,
            "number": item.get("number"),
            "title": item.get("title", ""),
            "url": item.get("url", ""),
            "reason": blocked_reason(
                comments.get(f"{kind}:{item.get('number')}", [])
            ),
        }
        for kind in ("issue", "pr")
        for item in groups[kind]
        if BLOCKED_LABEL in names(item)
    ]
    blocked.sort(key=lambda row: (row.get("number") or 0, row["kind"]))

    board = {
        "repo": snapshot.get("repo", ""),
        "paused": paused,
        "generated": datetime.fromtimestamp(now, timezone.utc).strftime(
            "%Y-%m-%dT%H:%M:%SZ"
        ),
        "queues": queues,
        "wip": wip,
        "blocked": blocked,
        "models": models if models is not None else role_models(""),
        "gaps": gaps if gaps is not None else [],
    }
    # An absent report is a fact (no loop has ticked here), so it is left out of
    # the JSON rather than rendered as an invented empty object.
    if loop is not None:
        board["loop"] = loop
        paused_role = loop_paused_role(loop, now)
        if paused_role is not None:
            board["paused_role"] = paused_role
    return board


def loop_paused_role(loop: dict | None, now: int) -> dict | None:
    """The role a vendor strike paused, while the pause still stands (#31).

    `loop.json` writes `paused: {role, until}`. A missing role, an `until` that
    is not an ISO UTC timestamp, or one already behind us is not a fact the
    board should draw: the file is replaced by the next tick and the role
    resumes on its own.
    """
    paused = (loop or {}).get("paused")
    if not isinstance(paused, dict):
        return None
    role = paused.get("role")
    until = paused.get("until")
    if not isinstance(role, str) or not role.strip():
        return None
    if not isinstance(until, str):
        return None
    try:
        when = datetime.strptime(until, "%Y-%m-%dT%H:%M:%SZ").replace(
            tzinfo=timezone.utc
        )
    except ValueError:
        return None
    if when.timestamp() <= now:
        return None
    return {"role": role.strip(), "until": until}


def loop_line(loop: dict | None) -> str:
    """The one `loop ...` line `status` and the board render.

    It reads the tick the loop last wrote: its state, the backoff window when a
    dispatch was refused, and the attempt that failed. With no report there is
    no loop to describe, and `not-running` says exactly that.
    """
    if not loop:
        return "loop state=not-running"
    tick = loop.get("tick") or {}
    parts = [f"loop state={tick.get('state') or 'unknown'}"]
    backoff = loop.get("backoff") or {}
    if backoff.get("reason"):
        parts.append(f"reason={backoff['reason']}")
    if backoff.get("until"):
        parts.append(f"until={backoff['until']}")
    attempt = loop.get("attempt") or {}
    if attempt.get("role"):
        parts.append(
            "attempt={} {} {}:{}".format(
                attempt.get("role"),
                attempt.get("task") or "-",
                attempt.get("result") or "refused",
                attempt.get("reason") or "-",
            )
        )
    return " ".join(parts)


def render_text(board: dict) -> str:
    lines = [
        f"repo={board['repo'] or '-'}",
        f"paused={'yes' if board['paused'] else 'no'}",
        loop_line(board.get("loop")),
    ]
    paused_role = board.get("paused_role")
    if paused_role:
        lines.append(
            "paused-role role={role} until={until} reason=vendor-strike".format(
                role=paused_role["role"], until=paused_role["until"]
            )
        )
    for row in board.get("gaps") or []:
        lines.append(
            "gap role={role} wait={wait}s".format(
                role=row["role"], wait=row["wait_seconds"]
            )
        )
    for row in board.get("models") or []:
        lines.append(
            "model role={role} name={name}".format(
                role=row["role"], name=row["model"] or "-"
            )
        )
    lines.append(f"generated={board['generated']}")
    for queue in board["queues"]:
        oldest = queue["oldest"] if queue["oldest"] is not None else "-"
        lines.append(
            "queue role={role} label={label} kind={kind} count={count} oldest={oldest}".format(
                role=queue["role"],
                label=queue["label"],
                kind=queue["kind"],
                count=queue["count"],
                oldest=oldest,
            )
        )
    for row in board["wip"]:
        remaining = row["remaining_minutes"]
        lines.append(
            "wip role={role} task={kind}/{number} agent={agent} remaining={remaining}".format(
                role=row["role"],
                kind=row["kind"],
                number=row["number"],
                agent=row["agent"] or "-",
                remaining="-" if remaining is None else f"{remaining}m",
            )
        )
    for row in board["blocked"]:
        lines.append(
            "blocked task={kind}/{number} title={title} reason={reason}".format(
                kind=row["kind"],
                number=row["number"],
                title=row["title"],
                reason=row["reason"] or "-",
            )
        )
    if not board["wip"]:
        lines.append("wip=-")
    if not board["blocked"]:
        lines.append("blocked=-")
    return "\n".join(lines)


def cell(text: str, width: int = 60) -> str:
    flat = " ".join(str(text or "").split()).replace("|", "\\|")
    if len(flat) > width:
        flat = flat[: width - 1].rstrip() + "…"
    return flat


def render_markdown(board: dict) -> str:
    paused = "**yes**" if board["paused"] else "**no**"
    lines = [
        "# Team board",
        "",
        f"`{board['repo'] or '-'}` · paused: {paused} · {board['generated']}",
        "",
        loop_line(board.get("loop")),
        "",
    ]
    paused_role = board.get("paused_role")
    if paused_role:
        lines += [
            "Role `{}` is paused by a vendor strike until {}.".format(
                paused_role["role"], paused_role["until"]
            ),
            "",
        ]
    gaps = board.get("gaps") or []
    if gaps:
        lines += [
            "Waiting on a gap: "
            + " · ".join(
                "{} {}s".format(row["role"], row["wait_seconds"])
                for row in gaps
            ),
            "",
        ]
    lines += [
        "Models: "
        + " · ".join(
            "{} `{}`".format(row["role"], row["model"] or "-")
            for row in board.get("models") or []
        ),
        "",
        "Goal: [VISION.md](VISION.md) · rules: [docs/protocol.md](docs/protocol.md)",
        "",
        "## Queues",
        "",
    ]
    if any(queue["count"] for queue in board["queues"]):
        lines += [
            "| Role | Queue | Waiting | Oldest |",
            "| --- | --- | ---: | --- |",
        ]
        for queue in board["queues"]:
            oldest = (
                f"#{queue['oldest']} {cell(queue['oldest_title'])}"
                if queue["oldest"] is not None
                else "-"
            )
            lines.append(
                f"| {queue['role']} | `{queue['label']}` | {queue['count']} | {oldest} |"
            )
    else:
        lines.append("Nothing queued.")

    lines += ["", "## In flight", ""]
    if board["wip"]:
        lines += ["| Role | Task | Agent | Lease |", "| --- | --- | --- | ---: |"]
        for row in board["wip"]:
            remaining = row["remaining_minutes"]
            lease = "-" if remaining is None else f"{remaining} min"
            lines.append(
                "| {role} | #{number} {title} | `{agent}` | {lease} |".format(
                    role=row["role"],
                    number=row["number"],
                    title=cell(row["title"], 50),
                    agent=row["agent"] or "-",
                    lease=lease,
                )
            )
    else:
        lines.append("No agent holds a task.")

    lines += ["", "## Blocked", ""]
    if board["blocked"]:
        for row in board["blocked"]:
            reason = f" — `{row['reason']}`" if row["reason"] else ""
            lines.append(f"- #{row['number']} {cell(row['title'])}{reason}")
    else:
        lines.append("Nothing waits on a person.")
    lines.append("")
    return "\n".join(lines)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Render the fb-team board.")
    parser.add_argument("--format", choices=("text", "json", "markdown"), default="text")
    parser.add_argument("--input", type=Path, help="a snapshot file instead of gh")
    parser.add_argument("--gh", default="gh")
    parser.add_argument("--team-dir", default=".team")
    parser.add_argument("--limit", type=int, default=100)
    parser.add_argument(
        "--now", type=int, help="epoch seconds to render against (default: now)"
    )
    args = parser.parse_args(argv)

    paused = (Path(args.team_dir) / "PAUSED").exists()
    snapshot = (
        load_snapshot(args.input)
        if args.input
        else snapshot_from_gh(args.gh, args.limit)
    )
    now = args.now if args.now is not None else int(datetime.now(timezone.utc).timestamp())
    board = build(
        snapshot,
        now,
        paused,
        read_loop(Path(args.team_dir)),
        role_models(os.environ.get(MODELS_ENV, "")),
        role_gaps(Path(args.team_dir), os.environ.get(GAPS_ENV, ""), now),
    )

    if args.format == "json":
        print(json.dumps(board, indent=2, sort_keys=True))
    elif args.format == "markdown":
        print(render_markdown(board))
    else:
        print(render_text(board))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
