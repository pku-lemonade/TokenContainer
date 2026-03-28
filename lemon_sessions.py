#!/usr/bin/env python3
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError


@dataclass
class SessionRow:
    pid: int
    session_id: str
    cwd: str
    last_activity: datetime | None
    session_label: str
    last_prompt: str


@dataclass
class ProjectMetadataSummary:
    last_activity: datetime | None
    explicit_title: str
    first_user_text: str
    last_prompt: str
    latest_user_text: str
    slug: str


CONTAINER_CLAUDE_DIR = PurePosixPath("/home/node/.claude")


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


def parse_unix_millis(value: object) -> datetime | None:
    if not isinstance(value, (int, float)):
        return None
    try:
        return datetime.fromtimestamp(value / 1000, tz=timezone.utc)
    except (OverflowError, OSError, ValueError):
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


def resolve_host_claude_dir(host_claude_dir: str | None) -> Path | None:
    if not host_claude_dir:
        return None
    path = Path(host_claude_dir)
    if not path.is_dir():
        return None
    return path


def container_path_to_host_path(container_path: str, host_claude_dir: str | None) -> Path | None:
    host_root = resolve_host_claude_dir(host_claude_dir)
    if host_root is None:
        return None
    try:
        relative = PurePosixPath(container_path).relative_to(CONTAINER_CLAUDE_DIR)
    except ValueError:
        return None
    return host_root.joinpath(*relative.parts)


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
    host_claude_dir: str | None = None,
) -> str | None:
    host_path = container_path_to_host_path(path, host_claude_dir)
    if host_path is not None:
        try:
            return host_path.read_text(encoding="utf-8")
        except OSError:
            pass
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


def read_container_files(
    *,
    service_url: str,
    exec_user: str,
    container_name: str,
    paths: list[str],
    host_claude_dir: str | None = None,
) -> dict[str, str]:
    if not paths:
        return {}
    files: dict[str, str] = {}
    pending_paths = paths
    if resolve_host_claude_dir(host_claude_dir) is not None:
        pending_paths = []
        for path in paths:
            host_path = container_path_to_host_path(path, host_claude_dir)
            if host_path is None:
                pending_paths.append(path)
                continue
            try:
                files[path] = host_path.read_text(encoding="utf-8")
            except OSError:
                pending_paths.append(path)
        if not pending_paths:
            return files
    script = """
import json
import sys

files = {}
for path in sys.argv[1:]:
    try:
        with open(path, "r", encoding="utf-8") as handle:
            files[path] = handle.read()
    except OSError:
        continue
json.dump(files, sys.stdout)
"""
    result = podman_exec(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        container_command=["python3", "-c", script, *pending_paths],
        check=False,
    )
    if result.returncode != 0 or not result.stdout:
        return files
    try:
        data = json.loads(result.stdout)
    except json.JSONDecodeError:
        return files
    if not isinstance(data, dict):
        return files
    for path, content in data.items():
        if isinstance(path, str) and isinstance(content, str):
            files[path] = content
    return files


def summarize_container_project_files(
    *,
    service_url: str,
    exec_user: str,
    container_name: str,
    paths: list[str],
    host_claude_dir: str | None = None,
) -> dict[str, ProjectMetadataSummary]:
    if not paths:
        return {}
    summaries: dict[str, ProjectMetadataSummary] = {}
    pending_paths = paths
    if resolve_host_claude_dir(host_claude_dir) is not None:
        pending_paths = []
        for path in paths:
            host_path = container_path_to_host_path(path, host_claude_dir)
            if host_path is None:
                pending_paths.append(path)
                continue
            summary = summarize_project_file(host_path)
            if summary is not None:
                summaries[path] = summary
                continue
            pending_paths.append(path)
        if not pending_paths:
            return summaries
    script = r"""
import json
import sys
from datetime import datetime

PREFIXES = (
    "<local-command-caveat>",
    "<command-name>",
    "<local-command-stdout>",
    "<tool_use_error>",
)


def sanitize_text(value):
    if not isinstance(value, str):
        return ""
    text = " ".join(value.split())
    for prefix in PREFIXES:
        if text.startswith(prefix):
            return ""
    return text.strip()


def extract_user_content(message):
    if not isinstance(message, dict):
        return ""
    content = message.get("content")
    if isinstance(content, str):
        return sanitize_text(content)
    if isinstance(content, list):
        parts = []
        for item in content:
            if not isinstance(item, dict):
                continue
            if item.get("type") == "text" and isinstance(item.get("text"), str):
                text = sanitize_text(item["text"])
                if text:
                    parts.append(text)
        return sanitize_text(" ".join(parts))
    return ""


def extract_user_text_from_entry(entry):
    if entry.get("type") != "user":
        return ""
    return extract_user_content(entry.get("message"))


def find_explicit_session_title(value):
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


def parse_timestamp(value):
    if not value:
        return None
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None


summaries = {}
for path in sys.argv[1:]:
    last_activity = None
    explicit_title = ""
    first_user_text = ""
    last_prompt = ""
    latest_user_text = ""
    slug = ""
    try:
        with open(path, "r", encoding="utf-8") as handle:
            for raw_line in handle:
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
    except OSError:
        continue

    summaries[path] = {
        "last_activity": last_activity.isoformat() if last_activity else None,
        "explicit_title": explicit_title,
        "first_user_text": first_user_text,
        "last_prompt": last_prompt,
        "latest_user_text": latest_user_text,
        "slug": slug,
    }

json.dump(summaries, sys.stdout)
"""
    result = podman_exec(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        container_command=["python3", "-c", script, *pending_paths],
        check=False,
    )
    if result.returncode != 0 or not result.stdout:
        return summaries
    try:
        data = json.loads(result.stdout)
    except json.JSONDecodeError:
        return summaries
    if not isinstance(data, dict):
        return summaries
    for path, raw_summary in data.items():
        if not isinstance(path, str) or not isinstance(raw_summary, dict):
            continue
        summaries[path] = ProjectMetadataSummary(
            last_activity=parse_timestamp(raw_summary.get("last_activity")),
            explicit_title=raw_summary.get("explicit_title") if isinstance(raw_summary.get("explicit_title"), str) else "",
            first_user_text=raw_summary.get("first_user_text") if isinstance(raw_summary.get("first_user_text"), str) else "",
            last_prompt=raw_summary.get("last_prompt") if isinstance(raw_summary.get("last_prompt"), str) else "",
            latest_user_text=raw_summary.get("latest_user_text") if isinstance(raw_summary.get("latest_user_text"), str) else "",
            slug=raw_summary.get("slug") if isinstance(raw_summary.get("slug"), str) else "",
        )
    return summaries


def summarize_project_file(path: Path) -> ProjectMetadataSummary | None:
    last_activity: datetime | None = None
    explicit_title = ""
    first_user_text = ""
    last_prompt = ""
    latest_user_text = ""
    slug = ""
    try:
        with path.open("r", encoding="utf-8") as handle:
            for raw_line in handle:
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
    except OSError:
        return None

    return ProjectMetadataSummary(
        last_activity=last_activity,
        explicit_title=explicit_title,
        first_user_text=first_user_text,
        last_prompt=last_prompt,
        latest_user_text=latest_user_text,
        slug=slug,
    )


def iter_project_paths(cwd: str, session_id: str) -> list[str]:
    project_root = PurePosixPath("/home/node/.claude/projects")
    project_keys: list[str] = []
    for project_key in (
        cwd.replace("/", "-"),
        re.sub(r"[^A-Za-z0-9]", "-", cwd),
    ):
        if project_key not in project_keys:
            project_keys.append(project_key)
    return [str(project_root / project_key / f"{session_id}.jsonl") for project_key in project_keys]


def list_session_files(
    *,
    service_url: str,
    exec_user: str,
    container_name: str,
    host_claude_dir: str | None = None,
) -> list[str]:
    host_root = resolve_host_claude_dir(host_claude_dir)
    if host_root is not None:
        session_dir = host_root / "sessions"
        if session_dir.is_dir() and os.access(session_dir, os.R_OK | os.X_OK):
            try:
                return [
                    str(CONTAINER_CLAUDE_DIR / "sessions" / path.name)
                    for path in sorted(session_dir.glob("*.json"))
                ]
            except OSError:
                pass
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
    command = build_podman_base(service_url)
    command.extend(["top", container_name, "pid", "comm"])
    result = run_command(command)
    live_pids: set[int] = set()
    for index, line in enumerate(result.stdout.splitlines()):
        if index == 0:
            continue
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
    host_claude_dir: str | None = None,
) -> tuple[dict[str, str], dict[str, str]]:
    content = read_container_file(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        path="/home/node/.claude/history.jsonl",
        host_claude_dir=host_claude_dir,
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
    fallback_activity: datetime | None,
    project_summaries_by_path: dict[str, ProjectMetadataSummary],
) -> tuple[datetime | None, str, str]:
    summary = None
    for project_path in iter_project_paths(cwd, session_id):
        summary = project_summaries_by_path.get(project_path)
        if summary:
            break
    if summary is None:
        fallback_label = first_history_titles.get(session_id) or latest_history_titles.get(session_id) or "-"
        return fallback_activity, fallback_label, fallback_label

    session_label = (
        summary.explicit_title
        or summary.first_user_text
        or first_history_titles.get(session_id)
        or summary.slug
        or latest_history_titles.get(session_id)
        or summary.last_prompt
        or summary.latest_user_text
        or "-"
    )
    recent_prompt = summary.latest_user_text or summary.last_prompt or latest_history_titles.get(session_id) or session_label
    return summary.last_activity or fallback_activity, session_label, recent_prompt


def load_live_sessions(
    *,
    service_url: str,
    exec_user: str,
    container_name: str,
    host_claude_dir: str | None = None,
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
        host_claude_dir=host_claude_dir,
    )
    rows: list[SessionRow] = []
    session_paths = list_session_files(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        host_claude_dir=host_claude_dir,
    )
    session_contents_by_path = read_container_files(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        paths=session_paths,
        host_claude_dir=host_claude_dir,
    )
    live_sessions: list[tuple[int, str, str, datetime | None]] = []

    for session_path in session_paths:
        content = session_contents_by_path.get(session_path)
        if not content:
            continue
        try:
            session = json.loads(content)
        except json.JSONDecodeError:
            continue

        pid = session.get("pid")
        session_id = session.get("sessionId")
        cwd = session.get("cwd")
        started_at = parse_unix_millis(session.get("startedAt"))
        if not isinstance(pid, int) or pid not in live_pids:
            continue
        if not isinstance(session_id, str) or not isinstance(cwd, str):
            continue
        live_sessions.append((pid, session_id, cwd, started_at))

    project_paths: list[str] = []
    for _, session_id, cwd, _ in live_sessions:
        for project_path in iter_project_paths(cwd, session_id):
            if project_path not in project_paths:
                project_paths.append(project_path)
    project_summaries_by_path = summarize_container_project_files(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        paths=project_paths,
        host_claude_dir=host_claude_dir,
    )

    for pid, session_id, cwd, started_at in live_sessions:
        last_activity, session_label, last_prompt = load_project_metadata(
            service_url=service_url,
            exec_user=exec_user,
            container_name=container_name,
            session_id=session_id,
            cwd=cwd,
            first_history_titles=first_history_titles,
            latest_history_titles=latest_history_titles,
            fallback_activity=started_at,
            project_summaries_by_path=project_summaries_by_path,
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


def dedupe_session_rows(rows: list[SessionRow]) -> list[SessionRow]:
    epoch = datetime.fromtimestamp(0, tz=timezone.utc)
    best_rows: dict[str, SessionRow] = {}
    for row in rows:
        current = best_rows.get(row.session_id)
        if current is None:
            best_rows[row.session_id] = row
            continue
        current_key = (current.last_activity or epoch, current.pid)
        row_key = (row.last_activity or epoch, row.pid)
        if row_key > current_key:
            best_rows[row.session_id] = row
    deduped_rows = list(best_rows.values())
    deduped_rows.sort(
        key=lambda row: (row.last_activity or epoch, row.pid),
        reverse=True,
    )
    return deduped_rows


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
    host_claude_dir: str | None = None,
) -> tuple[int, str] | None:
    sessions = load_live_sessions(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        host_claude_dir=host_claude_dir,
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
    host_claude_dir: str | None = None,
) -> int:
    resolved = resolve_session_target(
        service_url=service_url,
        exec_user=exec_user,
        container_name=container_name,
        target=target,
        host_claude_dir=host_claude_dir,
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
    parser.add_argument("--host-claude-dir", default="")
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
            host_claude_dir=args.host_claude_dir or None,
        )
        print_rows(dedupe_session_rows(rows), args.time_zone)
        return 0

    if args.command == "kill":
        return kill_session(
            service_url=args.podman_service_url,
            exec_user=args.container_exec_user,
            container_name=args.container_name,
            target=args.target,
            force=args.force,
            host_claude_dir=args.host_claude_dir or None,
        )

    return 1


if __name__ == "__main__":
    raise SystemExit(main())
