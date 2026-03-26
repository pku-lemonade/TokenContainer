#!/usr/bin/env python3
import argparse
import json
import shutil
import subprocess
import sys
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import PurePosixPath


@dataclass
class SessionRow:
    session_id: str
    cwd: str
    last_activity: datetime | None
    title: str


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="List live Claude sessions in the shared container.")
    parser.add_argument("--container-name", required=True)
    parser.add_argument("--container-exec-user", required=True)
    parser.add_argument("--podman-service-url", default="")
    return parser.parse_args()


def podman_exec(args: argparse.Namespace, command: list[str]) -> str:
    podman_command = ["podman"]
    if args.podman_service_url:
      podman_command.extend(["--url", args.podman_service_url])
    podman_command.extend(
        ["exec", "--user", args.container_exec_user, args.container_name, *command]
    )
    result = subprocess.run(
        podman_command,
        check=True,
        capture_output=True,
        text=True,
    )
    return result.stdout


def list_live_pids(args: argparse.Namespace) -> set[int]:
    output = podman_exec(args, ["ps", "-eo", "pid=,comm="])
    live_pids: set[int] = set()
    for line in output.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) != 2:
            continue
        pid_str, command = parts
        if command != "claude":
            continue
        try:
            live_pids.add(int(pid_str))
        except ValueError:
            continue
    return live_pids


def read_container_file(args: argparse.Namespace, path: str) -> str | None:
    result = subprocess.run(
        [
            "podman",
            *(["--url", args.podman_service_url] if args.podman_service_url else []),
            "exec",
            "--user",
            args.container_exec_user,
            args.container_name,
            "cat",
            path,
        ],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        return None
    return result.stdout


def list_session_paths(args: argparse.Namespace) -> list[str]:
    output = podman_exec(
        args,
        [
            "find",
            "/home/node/.claude/sessions",
            "-maxdepth",
            "1",
            "-type",
            "f",
            "-name",
            "*.json",
            "-print",
        ],
    )
    return [line.strip() for line in output.splitlines() if line.strip()]


def parse_timestamp(value: str | None) -> datetime | None:
    if not value:
        return None
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None


def sanitize_text(value: str) -> str:
    text = " ".join(value.split())
    for prefix in (
        "<local-command-caveat>",
        "<command-name>",
        "<local-command-stdout>",
        "<tool_use_error>",
    ):
        if text.startswith(prefix):
            return ""
    return text.strip()


def shorten(text: str, width: int) -> str:
    if width <= 0:
        return ""
    if len(text) <= width:
        return text
    if width <= 3:
        return text[:width]
    return text[: width - 3] + "..."


def extract_user_content(message: object) -> str:
    if not isinstance(message, dict):
        return ""
    content = message.get("content")
    if isinstance(content, str):
        return sanitize_text(content)
    if isinstance(content, list):
        parts: list[str] = []
        for item in content:
            if not isinstance(item, dict):
                continue
            if item.get("type") == "text" and isinstance(item.get("text"), str):
                text = sanitize_text(item["text"])
                if text:
                    parts.append(text)
        return sanitize_text(" ".join(parts))
    return ""


def load_project_metadata(args: argparse.Namespace, session_id: str, cwd: str) -> tuple[datetime | None, str]:
    project_key = cwd.replace("/", "-")
    project_path = str(PurePosixPath("/home/node/.claude/projects") / project_key / f"{session_id}.jsonl")
    content = read_container_file(args, project_path)
    if not content:
        return None, "-"

    last_activity: datetime | None = None
    last_prompt = ""
    latest_user_text = ""
    slug = ""

    for raw_line in content.splitlines():
        raw_line = raw_line.strip()
        if not raw_line:
            continue
        try:
            entry = json.loads(raw_line)
        except json.JSONDecodeError:
            continue

        timestamp = parse_timestamp(entry.get("timestamp"))
        if timestamp and (last_activity is None or timestamp > last_activity):
            last_activity = timestamp

        snapshot = entry.get("snapshot")
        if isinstance(snapshot, dict):
            snapshot_timestamp = parse_timestamp(snapshot.get("timestamp"))
            if snapshot_timestamp and (last_activity is None or snapshot_timestamp > last_activity):
                last_activity = snapshot_timestamp

        if isinstance(entry.get("slug"), str) and entry["slug"].strip():
            slug = entry["slug"].strip()

        if entry.get("type") == "last-prompt" and isinstance(entry.get("lastPrompt"), str):
            text = sanitize_text(entry["lastPrompt"])
            if text:
                last_prompt = text

        if entry.get("type") == "user":
            text = extract_user_content(entry.get("message"))
            if text:
                latest_user_text = text

    title = last_prompt or latest_user_text or slug or "-"
    return last_activity, title


def format_age(value: datetime | None) -> str:
    if value is None:
        return "-"
    now = datetime.now(timezone.utc)
    delta = max(0, int((now - value.astimezone(timezone.utc)).total_seconds()))
    if delta < 60:
        return f"{delta}s ago"
    if delta < 3600:
        return f"{delta // 60}m ago"
    if delta < 86400:
        return f"{delta // 3600}h ago"
    return f"{delta // 86400}d ago"


def load_live_sessions(args: argparse.Namespace) -> list[SessionRow]:
    live_pids = list_live_pids(args)
    rows: list[SessionRow] = []

    for session_path in list_session_paths(args):
        content = read_container_file(args, session_path)
        if not content:
            continue
        try:
            session = json.loads(content)
        except json.JSONDecodeError:
            continue

        pid = session.get("pid")
        if not isinstance(pid, int) or pid not in live_pids:
            continue

        session_id = session.get("sessionId")
        cwd = session.get("cwd")
        if not isinstance(session_id, str) or not isinstance(cwd, str):
            continue

        last_activity, title = load_project_metadata(args, session_id, cwd)
        rows.append(SessionRow(session_id=session_id, cwd=cwd, last_activity=last_activity, title=title))

    rows.sort(key=lambda row: row.last_activity or datetime.fromtimestamp(0, tz=timezone.utc), reverse=True)
    return rows


def print_rows(rows: list[SessionRow]) -> None:
    if not rows:
        print("No running claude sessions found.", file=sys.stderr)
        return

    terminal_width = shutil.get_terminal_size((120, 20)).columns
    session_width = 36
    age_width = 10
    cwd_width = min(28, max(18, terminal_width // 5))
    title_width = max(24, terminal_width - age_width - session_width - cwd_width - 6)

    print(
        f"{'LAST_ACTIVE':<{age_width}} {'SESSION_ID':<{session_width}} "
        f"{'TITLE':<{title_width}} {'CWD':<{cwd_width}}"
    )
    for row in rows:
        print(
            f"{format_age(row.last_activity):<{age_width}} "
            f"{row.session_id:<{session_width}} "
            f"{shorten(row.title, title_width):<{title_width}} "
            f"{shorten(row.cwd, cwd_width):<{cwd_width}}"
        )


def main() -> int:
    args = parse_args()
    rows = load_live_sessions(args)
    print_rows(rows)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
