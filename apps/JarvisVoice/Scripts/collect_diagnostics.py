#!/usr/bin/env python3
"""Create a private, content-free JarvisVoice diagnostic archive."""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import pathlib
import platform
import plistlib
import re
import subprocess
import sys
import tarfile
import tempfile
from collections.abc import Iterable, Iterator
from typing import Any

SCHEMA_VERSION = 1
MAX_LOG_BYTES = 5 * 1024 * 1024
MAX_LOG_EVENTS = 5_000
MAX_CRASH_BYTES = 8 * 1024 * 1024
MAX_CRASH_REPORTS = 20
SUBSYSTEM = "com.andrej.jarvisvoice"

SAFE_EVENT_FIELDS: dict[str, set[str]] = {
    "startup": {"saved_listening", "microphone_status", "speech_status", "resume"},
    "listening_enabled": set(),
    "presence": {"armed", "display", "session", "input", "microphone"},
    "audio_capture_started": set(),
    "audio_capture_stopped": set(),
    "wake_detection_started": set(),
    "detected": {"final", "trailing_characters"},
    "command_capture_started": {"initial_characters", "initial_final"},
    "command_finalized_by_silence": {"characters"},
    "command_audio_finalized": {"fallback_characters", "local_available"},
    "local_transcription_used": {"characters"},
    "local_transcription_fallback": {"code"},
    "command_finalized": {"characters"},
    "codex_route": {"model", "effort"},
    "codex_job_started": {"id"},
    "codex_job_event": {"id", "state", "message_characters"},
    "command_capture_cancelled": set(),
    "voice_error": {"domain", "code"},
    "worker_ready": set(),
    "completed": {"characters", "error"},
    "orphan_workers_reaped": {"count"},
}
SAFE_VALUE = re.compile(r"^[A-Za-z0-9_.:+-]{1,128}$")
LOG_CATEGORY = re.compile(
    rf"\[{re.escape(SUBSYSTEM)}:(?P<category>[A-Za-z0-9_.-]+)\]\s+(?P<message>.*)$"
)
FIELD = re.compile(r"(?P<key>[A-Za-z_][A-Za-z0-9_]*)=(?P<value>[^\s]+)")
SAFE_SCALAR = re.compile(r"^[A-Za-z0-9_.:+ -]{0,160}$")

DEFAULTS_KEYS = (
    "JVOListeningEnabled",
    "JVOLogTranscripts",
    "JVOEnableGeminiQuestions",
    "JVOLocalWhisperExecutablePath",
    "JVOLocalWhisperModelPath",
    "JVORussianVoiceIdentifier",
    "JVOEnglishVoiceIdentifier",
    "JVOShowNotificationContent",
    "JVOSpeakResponseContent",
)


def utc_now() -> dt.datetime:
    return dt.datetime.now(dt.timezone.utc)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "Create a local-only JarvisVoice diagnostics archive. "
            "No transcript, prompt, response, raw stderr, audio, or credential is collected."
        )
    )
    parser.add_argument(
        "--since-minutes",
        type=int,
        default=30,
        help="bounded unified-log and crash window (1-1440; default: 30)",
    )
    parser.add_argument(
        "--output",
        type=pathlib.Path,
        help="new .tar.gz path; existing files are never overwritten",
    )
    parser.add_argument(
        "--preview",
        action="store_true",
        help="show the collection contract without reading logs or creating an archive",
    )
    parser.add_argument("--log-input", type=pathlib.Path, help=argparse.SUPPRESS)
    parser.add_argument("--crash-dir", type=pathlib.Path, help=argparse.SUPPRESS)
    parser.add_argument("--app-bundle", type=pathlib.Path, help=argparse.SUPPRESS)
    args = parser.parse_args()
    if not 1 <= args.since_minutes <= 1_440:
        parser.error("--since-minutes must be between 1 and 1440")
    return args


def preview_contract() -> dict[str, Any]:
    return {
        "schema_version": SCHEMA_VERSION,
        "creates_archive": False,
        "included": [
            "build and source revision",
            "macOS version and architecture",
            "configuration-presence booleans",
            "allowlisted content-free JarvisVoice events",
            "allowlisted JarvisVoice crash metadata",
        ],
        "excluded": [
            "transcripts, prompts, responses, and notifications",
            "tool arguments and results",
            "raw stdout and stderr",
            "audio and waveform data",
            "credentials, cookies, authorization values, and environment contents",
            "full personal paths, device UIDs, network addresses, and durable identity",
        ],
        "upload": "never",
        "archive_mode": "0600",
    }


def iter_bounded_lines(stream: Iterable[str]) -> Iterator[str]:
    consumed = 0
    for line in stream:
        consumed += len(line.encode("utf-8", errors="ignore"))
        if consumed > MAX_LOG_BYTES:
            break
        yield line


def log_lines(args: argparse.Namespace) -> Iterator[str]:
    if args.log_input is not None:
        with args.log_input.open("r", encoding="utf-8", errors="replace") as stream:
            yield from iter_bounded_lines(stream)
        return
    if platform.system() != "Darwin" or not pathlib.Path("/usr/bin/log").exists():
        return
    process = subprocess.Popen(
        [
            "/usr/bin/log",
            "show",
            "--style",
            "compact",
            "--last",
            f"{args.since_minutes}m",
            "--predicate",
            f'subsystem == "{SUBSYSTEM}"',
            "--info",
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    assert process.stdout is not None
    try:
        yield from iter_bounded_lines(process.stdout)
    finally:
        if process.poll() is None:
            process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=3)


def safe_log_event(line: str) -> dict[str, Any] | None:
    match = LOG_CATEGORY.search(line)
    if match is None:
        return None
    message = match.group("message").strip()
    first_token = message.split(maxsplit=1)[0] if message else ""
    event = first_token.partition("=")[0]
    allowed_fields = SAFE_EVENT_FIELDS.get(event)
    if allowed_fields is None:
        return None
    fields: dict[str, str] = {}
    for field_match in FIELD.finditer(message):
        key = field_match.group("key")
        value = field_match.group("value")
        if key in allowed_fields and SAFE_VALUE.fullmatch(value):
            fields[key] = value
    return {
        "category": match.group("category"),
        "event": event,
        "fields": fields,
    }


def collect_safe_events(args: argparse.Namespace) -> list[dict[str, Any]]:
    events: list[dict[str, Any]] = []
    for line in log_lines(args):
        event = safe_log_event(line)
        if event is not None:
            events.append(event)
            if len(events) >= MAX_LOG_EVENTS:
                break
    return events


def safe_scalar(value: Any) -> str | int | float | bool | None:
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        return value
    if isinstance(value, str) and SAFE_SCALAR.fullmatch(value):
        return value
    return None


def nested(mapping: Any, *keys: str) -> Any:
    current = mapping
    for key in keys:
        if not isinstance(current, dict):
            return None
        current = current.get(key)
    return current


def decode_crash_documents(raw: str) -> list[dict[str, Any]]:
    documents: list[dict[str, Any]] = []
    decoder = json.JSONDecoder()
    position = 0
    while position < len(raw) and len(documents) < 2:
        while position < len(raw) and raw[position].isspace():
            position += 1
        if position >= len(raw):
            break
        try:
            document, position = decoder.raw_decode(raw, position)
        except json.JSONDecodeError:
            break
        if isinstance(document, dict):
            documents.append(document)
    return documents


def crash_summary(path: pathlib.Path) -> dict[str, Any] | None:
    if path.stat().st_size > MAX_CRASH_BYTES:
        return {"parse_status": "skipped_too_large"}
    raw = path.read_text(encoding="utf-8", errors="replace")
    documents = decode_crash_documents(raw)
    if not documents:
        return {"parse_status": "unreadable"}
    header = documents[0]
    report = documents[-1]
    candidate_fields = {
        "app_name": header.get("app_name") or report.get("procName"),
        "timestamp": header.get("timestamp") or report.get("captureTime"),
        "app_version": header.get("app_version") or report.get("appVersion"),
        "build_version": header.get("build_version") or report.get("buildVersion"),
        "exception_type": nested(report, "exception", "type"),
        "exception_signal": nested(report, "exception", "signal"),
        "termination_namespace": nested(report, "termination", "namespace"),
        "termination_code": nested(report, "termination", "code"),
        "faulting_thread": report.get("faultingThread"),
        "uptime": report.get("uptime"),
        "os_version": nested(report, "osVersion", "train"),
    }
    summary = {
        key: safe
        for key, value in candidate_fields.items()
        if (safe := safe_scalar(value)) is not None
    }
    summary["parse_status"] = "summarized"
    return summary


def collect_crash_summaries(args: argparse.Namespace) -> list[dict[str, Any]]:
    crash_directory = args.crash_dir
    if crash_directory is None:
        crash_directory = pathlib.Path.home() / "Library/Logs/DiagnosticReports"
    if not crash_directory.is_dir():
        return []
    cutoff = utc_now().timestamp() - args.since_minutes * 60
    summaries: list[dict[str, Any]] = []
    candidates = sorted(
        (
            path
            for path in crash_directory.glob("*.ips")
            if "jarvisvoice" in path.name.lower().replace(" ", "")
        ),
        key=lambda path: path.stat().st_mtime,
        reverse=True,
    )
    for path in candidates:
        if path.stat().st_mtime < cutoff and args.crash_dir is None:
            continue
        try:
            summary = crash_summary(path)
        except (OSError, UnicodeError):
            summary = {"parse_status": "unreadable"}
        if summary is not None:
            summaries.append(summary)
        if len(summaries) >= MAX_CRASH_REPORTS:
            break
    return summaries


def defaults_presence() -> dict[str, bool]:
    if platform.system() != "Darwin" or not pathlib.Path("/usr/bin/defaults").exists():
        return {key: False for key in DEFAULTS_KEYS}
    presence: dict[str, bool] = {}
    for key in DEFAULTS_KEYS:
        result = subprocess.run(
            ["/usr/bin/defaults", "read", SUBSYSTEM, key],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=2,
            check=False,
        )
        presence[key] = result.returncode == 0
    return presence


def bundle_metadata(bundle: pathlib.Path) -> dict[str, str]:
    info_plist = bundle / "Contents/Info.plist"
    if not info_plist.is_file():
        return {}
    try:
        with info_plist.open("rb") as stream:
            info = plistlib.load(stream)
    except (OSError, plistlib.InvalidFileException):
        return {}
    mapping = {
        "bundle_id": "CFBundleIdentifier",
        "version": "CFBundleShortVersionString",
        "build": "CFBundleVersion",
    }
    result: dict[str, str] = {}
    for output_key, plist_key in mapping.items():
        value = safe_scalar(info.get(plist_key))
        if isinstance(value, str):
            result[output_key] = value
    return result


def source_revision(repository_root: pathlib.Path) -> str | None:
    result = subprocess.run(
        ["git", "-C", str(repository_root), "rev-parse", "HEAD"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        timeout=3,
        check=False,
    )
    revision = result.stdout.strip()
    return revision if result.returncode == 0 and re.fullmatch(r"[0-9a-f]{40,64}", revision) else None


def source_worktree_dirty(repository_root: pathlib.Path) -> bool | None:
    result = subprocess.run(
        ["git", "-C", str(repository_root), "status", "--porcelain"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        timeout=3,
        check=False,
    )
    return bool(result.stdout) if result.returncode == 0 else None


def private_write(path: pathlib.Path, content: str) -> None:
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
        stream.write(content)


def archive_filter(info: tarfile.TarInfo) -> tarfile.TarInfo:
    info.uid = 0
    info.gid = 0
    info.uname = ""
    info.gname = ""
    info.mode = 0o700 if info.isdir() else 0o600
    return info


def create_archive(args: argparse.Namespace) -> pathlib.Path:
    script = pathlib.Path(__file__).resolve()
    repository_root = script.parents[3]
    app_root = script.parents[1]
    bundle = args.app_bundle or (app_root / ".build/Jarvis Voice.app")
    generated_at = utc_now()
    events = collect_safe_events(args)
    crashes = collect_crash_summaries(args)
    manifest: dict[str, Any] = {
        "schema_version": SCHEMA_VERSION,
        "generated_at": generated_at.isoformat(),
        "window_minutes": args.since_minutes,
        "system": {
            "name": platform.system(),
            "version": platform.mac_ver()[0],
            "architecture": platform.machine(),
        },
        "build": bundle_metadata(bundle),
        "source_revision": source_revision(repository_root),
        "source_worktree_dirty": source_worktree_dirty(repository_root),
        "configuration_presence": defaults_presence(),
        "counts": {
            "safe_log_events": len(events),
            "crash_summaries": len(crashes),
        },
        "privacy_contract": preview_contract(),
    }
    timestamp = generated_at.strftime("%Y%m%dT%H%M%SZ")
    output = args.output or pathlib.Path.cwd() / f"jarvisvoice-diagnostics-{timestamp}.tar.gz"
    if not str(output).endswith(".tar.gz"):
        output = pathlib.Path(f"{output}.tar.gz")
    output = output.expanduser().resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        raise FileExistsError(f"refusing to overwrite existing archive: {output}")

    old_umask = os.umask(0o077)
    try:
        with tempfile.TemporaryDirectory(prefix="jarvisvoice-diagnostics-") as temporary:
            root = pathlib.Path(temporary) / "jarvisvoice-diagnostics"
            root.mkdir(mode=0o700)
            private_write(root / "manifest.json", json.dumps(manifest, indent=2, sort_keys=True) + "\n")
            private_write(
                root / "events.jsonl",
                "".join(json.dumps(event, sort_keys=True) + "\n" for event in events),
            )
            private_write(
                root / "crashes.jsonl",
                "".join(json.dumps(crash, sort_keys=True) + "\n" for crash in crashes),
            )
            descriptor = os.open(output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(descriptor, "wb") as archive_stream:
                with tarfile.open(fileobj=archive_stream, mode="w:gz") as archive:
                    archive.add(root, arcname=root.name, filter=archive_filter)
            output.chmod(0o600)
    finally:
        os.umask(old_umask)
    return output


def main() -> int:
    args = parse_args()
    if args.preview:
        print(json.dumps(preview_contract(), indent=2, sort_keys=True))
        return 0
    try:
        output = create_archive(args)
    except (FileExistsError, OSError, subprocess.SubprocessError) as error:
        print(f"diagnostics failed: {error}", file=sys.stderr)
        return 1
    print(output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
