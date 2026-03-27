#!/usr/bin/env python3
import argparse
import json
import shutil
import subprocess
import sys
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import PurePosixPath
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError


@dataclass
class SessionRow:
    pid: int
    session_id: str
    cwd: str
    last_activity: datetime | None
    session_label: str
    last_prompt: str


def build_podman_base(service_url: str) -> list[str]:
    command = ["podman"]
    if service_url:
        command.extend(["--url", service_url])
    return command


def run_command(command: list[str], check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(command, check=check, capture_output=True, text=True)


def podman_exec(
    *,
    service_url: str,
    exec_user: str,
    container_name: str,
    container_command: list[str],
    check: bool = True,
) -> subprocess.CompletedProcess[str]:
    command = build_podman_base(service_url)
    command.extend(
        ["exec", "--user", exec_user, container_name, *container_command]
    )
    return run_command(command, check=check)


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


def read_container_file(
    *,
    service_url: str,
    exec_user: str,
    container_name: str,
    path: str,
) -> str | None:
    result = podman_exec(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        container_command=["cat", path],
        check=False,
    )
    if result.returncode != 0:
        return None
    return result.stdout


def list_session_files(
    *,
    service_url: str,
    exec_user: str,
    container_name: str,
) -> list[str]:
    result = podman_exec(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        container_command=[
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
    return [line.strip() for line in result.stdout.splitlines() if line.strip()]


def list_live_pids(
    *,
    service_url: str,
    exec_user: str,
    container_name: str,
) -> set[int]:
    result = podman_exec(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        container_command=["ps", "-eo", "pid=,comm="],
    )
    live_pids: set[int] = set()
    for line in result.stdout.splitlines():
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


def load_history_titles(
    *,
    service_url: str,
    exec_user: str,
    container_name: str,
) -> tuple[dict[str, str], dict[str, str]]:
    content = read_container_file(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        path="/home/node/.claude/history.jsonl",
    )
    first_titles: dict[str, tuple[int, str]] = {}
    latest_titles: dict[str, tuple[int, str]] = {}
    if not content:
        return {}, {}

    for raw_line in content.splitlines():
        raw_line = raw_line.strip()
        if not raw_line:
            continue
        try:
            entry = json.loads(raw_line)
        except json.JSONDecodeError:
            continue

        session_id = entry.get("sessionId")
        display = entry.get("display")
        timestamp = entry.get("timestamp")
        if not isinstance(session_id, str) or not isinstance(display, str):
            continue
        display = sanitize_text(display)
        if not display:
            continue
        ts_value = int(timestamp) if isinstance(timestamp, (int, float)) else 0
        first_prev = first_titles.get(session_id)
        if first_prev is None or ts_value <= first_prev[0]:
            first_titles[session_id] = (ts_value, display)
        latest_prev = latest_titles.get(session_id)
        if latest_prev is None or ts_value >= latest_prev[0]:
            latest_titles[session_id] = (ts_value, display)

    return (
        {session_id: title for session_id, (_, title) in first_titles.items()},
        {session_id: title for session_id, (_, title) in latest_titles.items()},
    )


def extract_user_text_from_entry(entry: dict) -> str:
    if entry.get("type") != "user":
        return ""
    return extract_user_content(entry.get("message"))


def find_explicit_session_title(value: object) -> str:
    if isinstance(value, dict):
        for key in ("sessionTitle", "conversationTitle", "customTitle", "sessionName", "title"):
            title = value.get(key)
            if isinstance(title, str):
                title = sanitize_text(title)
                if title:
                    return title
        for child in value.values():
            title = find_explicit_session_title(child)
            if title:
                return title
    elif isinstance(value, list):
        for child in value:
            title = find_explicit_session_title(child)
            if title:
                return title
    return ""


def load_project_metadata(
    *,
    service_url: str,
    exec_user: str,
    container_name: str,
    session_id: str,
    cwd: str,
    first_history_titles: dict[str, str],
    latest_history_titles: dict[str, str],
) -> tuple[datetime | None, str, str]:
    project_key = cwd.replace("/", "-")
    project_path = str(PurePosixPath("/home/node/.claude/projects") / project_key / f"{session_id}.jsonl")
    content = read_container_file(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        path=project_path,
    )
    if not content:
        fallback_label = first_history_titles.get(session_id) or latest_history_titles.get(session_id) or "-"
        return None, fallback_label, fallback_label

    last_activity: datetime | None = None
    explicit_title = ""
    first_user_text = ""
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

        if not explicit_title:
            explicit_title = find_explicit_session_title(entry)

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

        text = extract_user_text_from_entry(entry)
        if text:
            if not first_user_text:
                first_user_text = text
            latest_user_text = text

    session_label = (
        explicit_title
        or first_user_text
        or first_history_titles.get(session_id)
        or slug
        or latest_history_titles.get(session_id)
        or last_prompt
        or latest_user_text
        or "-"
    )
    recent_prompt = latest_user_text or last_prompt or latest_history_titles.get(session_id) or session_label
    return last_activity, session_label, recent_prompt


def load_live_sessions(
    *,
    service_url: str,
    exec_user: str,
    container_name: str,
) -> list[SessionRow]:
    live_pids = list_live_pids(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
    )
    first_history_titles, latest_history_titles = load_history_titles(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
    )
    rows: list[SessionRow] = []

    for session_path in list_session_files(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
    ):
        content = read_container_file(
            service_url=service_url,
            exec_user=exec_user,
            container_name=container_name,
            path=session_path,
        )
        if not content:
            continue
        try:
            session = json.loads(content)
        except json.JSONDecodeError:
            continue

        pid = session.get("pid")
        session_id = session.get("sessionId")
        cwd = session.get("cwd")
        if not isinstance(pid, int) or pid not in live_pids:
            continue
        if not isinstance(session_id, str) or not isinstance(cwd, str):
            continue

        last_activity, session_label, last_prompt = load_project_metadata(
            service_url=service_url,
            exec_user=exec_user,
            container_name=container_name,
            session_id=session_id,
            cwd=cwd,
            first_history_titles=first_history_titles,
            latest_history_titles=latest_history_titles,
        )
        rows.append(
            SessionRow(
                pid=pid,
                session_id=session_id,
                cwd=cwd,
                last_activity=last_activity,
                session_label=session_label,
                last_prompt=last_prompt,
            )
        )

    rows.sort(key=lambda row: row.last_activity or datetime.fromtimestamp(0, tz=timezone.utc), reverse=True)
    return rows


def build_timezone(time_zone_name: str) -> timezone | ZoneInfo:
    if not time_zone_name:
        return datetime.now().astimezone().tzinfo or timezone.utc
    try:
        return ZoneInfo(time_zone_name)
    except ZoneInfoNotFoundError:
        return timezone.utc


def format_timestamp(value: datetime | None, time_zone_name: str) -> str:
    if value is None:
        return "-"
    target_tz = build_timezone(time_zone_name)
    return value.astimezone(target_tz).strftime("%m-%d %H:%M")


def print_rows(rows: list[SessionRow], time_zone_name: str) -> None:
    if not rows:
        print("No running claude sessions found.", file=sys.stderr)
        return

    terminal_width = shutil.get_terminal_size((120, 20)).columns
    activity_width = 11
    session_width = 36
    cwd_width = min(28, max(18, terminal_width // 5))
    session_label_width = max(28, terminal_width - activity_width - session_width - cwd_width - 6)

    print(
        f"{'LAST_ACTIVE':<{activity_width}} {'SESSION_ID':<{session_width}} "
        f"{'SESSION':<{session_label_width}} {'CWD':<{cwd_width}}"
    )
    for row in rows:
        print(
            f"{format_timestamp(row.last_activity, time_zone_name):<{activity_width}} "
            f"{row.session_id:<{session_width}} "
            f"{shorten(row.session_label, session_label_width):<{session_label_width}} "
            f"{shorten(row.cwd, cwd_width):<{cwd_width}}"
        )


def resolve_session_target(
    *,
    service_url: str,
    exec_user: str,
    container_name: str,
    target: str,
) -> tuple[int, str] | None:
    sessions = load_live_sessions(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
    )

    if target.isdigit():
        pid = int(target)
        for row in sessions:
            if row.pid == pid:
                return row.pid, row.session_id
        return None

    exact_matches = [row for row in sessions if row.session_id == target]
    if exact_matches:
        row = exact_matches[0]
        return row.pid, row.session_id

    prefix_matches = [row for row in sessions if row.session_id.startswith(target)]
    if len(prefix_matches) == 1:
        row = prefix_matches[0]
        return row.pid, row.session_id
    if len(prefix_matches) > 1:
        print(f"Session ID prefix is ambiguous: {target}", file=sys.stderr)
        return None

    return None


def kill_session(
    *,
    service_url: str,
    exec_user: str,
    container_name: str,
    target: str,
    force: bool,
) -> int:
    resolved = resolve_session_target(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        target=target,
    )
    if resolved is None:
        print(f"No live Claude session matches: {target}", file=sys.stderr)
        return 1

    pid, session_id = resolved
    signal_name = "-KILL" if force else "-TERM"
    podman_exec(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        container_command=["kill", signal_name, str(pid)],
    )
    print(f"Killed Claude session {session_id} (pid {pid})")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Manage live Claude sessions in the shared container.")
    parser.add_argument("--container-name", required=True)
    parser.add_argument("--container-exec-user", required=True)
    parser.add_argument("--podman-service-url", default="")
    parser.add_argument("--time-zone", default="")

    subparsers = parser.add_subparsers(dest="command", required=True)
    subparsers.add_parser("ps", help="List live Claude sessions")

    kill_parser = subparsers.add_parser("kill", help="Kill a live Claude session by session ID or PID")
    kill_parser.add_argument("target")
    kill_parser.add_argument("--force", action="store_true")
    return parser


def main() -> int:
    args = build_parser().parse_args()

    if args.command == "ps":
        rows = load_live_sessions(
            service_url=args.podman_service_url,
            exec_user=args.container_exec_user,
            container_name=args.container_name,
        )
        print_rows(rows, args.time_zone)
        return 0

    if args.command == "kill":
        return kill_session(
            service_url=args.podman_service_url,
            exec_user=args.container_exec_user,
            container_name=args.container_name,
            target=args.target,
            force=args.force,
        )

    return 1


if __name__ == "__main__":
    raise SystemExit(main())
