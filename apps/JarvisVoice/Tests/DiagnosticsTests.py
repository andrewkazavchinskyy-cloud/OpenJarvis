#!/usr/bin/env python3
"""Privacy and permissions tests for the local diagnostics collector."""

from __future__ import annotations

import json
import pathlib
import stat
import subprocess
import sys
import tarfile
import tempfile


def assert_true(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def main() -> None:
    app_root = pathlib.Path(__file__).resolve().parents[1]
    collector = app_root / "Scripts/collect_diagnostics.py"
    sentinels = (
        "PRIVATE_VOICE_SENTINEL",
        "RAW_STDERR_SENTINEL",
        "TOKEN_SENTINEL",
        "DEVICE_UID_SENTINEL",
        "/Users/example/Private",
    )
    with tempfile.TemporaryDirectory(prefix="jarvisvoice-diagnostics-test-") as temporary:
        root = pathlib.Path(temporary)
        log_fixture = root / "logs.txt"
        log_fixture.write_text(
            "\n".join(
                [
                    "[com.andrej.jarvisvoice:voice] listening_enabled=1",
                    "[com.andrej.jarvisvoice:voice] presence armed=1 display=1 "
                    "session=1 input=1 microphone=1 reason=PRIVATE_VOICE_SENTINEL",
                    "[com.andrej.jarvisvoice:wake] transcript final=1 "
                    "text=PRIVATE_VOICE_SENTINEL",
                    "[com.andrej.jarvisvoice:voice] audio_capture_started "
                    "uid=DEVICE_UID_SENTINEL",
                    "[com.andrej.jarvisvoice:voice] voice_error "
                    "domain=com.example code=42 message=RAW_STDERR_SENTINEL",
                    "[com.andrej.jarvisvoice:voice] command_finalized characters=12 "
                    "path=/Users/example/Private token=TOKEN_SENTINEL",
                    "[com.andrej.jarvisvoice:voice] completely_unknown "
                    "text=PRIVATE_VOICE_SENTINEL",
                ]
            )
            + "\n",
            encoding="utf-8",
        )
        crash_directory = root / "crashes"
        crash_directory.mkdir()
        crash = crash_directory / "JarvisVoice-test.ips"
        crash.write_text(
            json.dumps(
                {
                    "app_name": "JarvisVoice",
                    "timestamp": "2026-07-25 07:00:00.00 +0000",
                    "app_version": "0.1.0",
                }
            )
            + "\n"
            + json.dumps(
                {
                    "procName": "JarvisVoice",
                    "exception": {"type": "EXC_BAD_ACCESS", "signal": "SIGSEGV"},
                    "termination": {"namespace": "SIGNAL", "code": 11},
                    "faultingThread": 4,
                    "osVersion": {"train": "macOS 15.5"},
                    "path": "/Users/example/Private/JarvisVoice",
                    "raw_stderr": "RAW_STDERR_SENTINEL",
                    "transcript": "PRIVATE_VOICE_SENTINEL",
                    "token": "TOKEN_SENTINEL",
                }
            )
            + "\n",
            encoding="utf-8",
        )
        archive_path = root / "bundle.tar.gz"
        completed = subprocess.run(
            [
                sys.executable,
                str(collector),
                "--since-minutes",
                "30",
                "--output",
                str(archive_path),
                "--log-input",
                str(log_fixture),
                "--crash-dir",
                str(crash_directory),
            ],
            cwd=app_root,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
        )
        assert_true(completed.returncode == 0, completed.stderr)
        assert_true(
            stat.S_IMODE(archive_path.stat().st_mode) == 0o600,
            "The diagnostics archive must be mode 0600.",
        )
        with tarfile.open(archive_path, "r:gz") as archive:
            members = archive.getmembers()
            assert_true(
                all(member.mode == (0o700 if member.isdir() else 0o600) for member in members),
                "Archive member modes must be private.",
            )
            payload = b"".join(
                archive.extractfile(member).read()
                for member in members
                if member.isfile() and archive.extractfile(member) is not None
            ).decode("utf-8")
        for sentinel in sentinels:
            assert_true(sentinel not in payload, f"Sensitive sentinel survived: {sentinel}")
        assert_true(
            '"event": "listening_enabled"' in payload
            and '"event": "voice_error"' in payload
            and '"code": "42"' in payload,
            "Allowlisted content-free events must remain useful.",
        )
        assert_true(
            '"exception_type": "EXC_BAD_ACCESS"' in payload
            and '"exception_signal": "SIGSEGV"' in payload,
            "Crash summaries must retain allowlisted failure metadata.",
        )

        preview = subprocess.run(
            [sys.executable, str(collector), "--preview"],
            cwd=app_root,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
        )
        assert_true(preview.returncode == 0, preview.stderr)
        preview_payload = json.loads(preview.stdout)
        assert_true(
            preview_payload["creates_archive"] is False
            and preview_payload["upload"] == "never",
            "Preview must be side-effect-free and state the no-upload contract.",
        )

        duplicate = subprocess.run(
            [
                sys.executable,
                str(collector),
                "--output",
                str(archive_path),
                "--log-input",
                str(log_fixture),
                "--crash-dir",
                str(crash_directory),
            ],
            cwd=app_root,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        assert_true(duplicate.returncode != 0, "Existing archives must never be overwritten.")
    print("DiagnosticsTests: PASS")


if __name__ == "__main__":
    main()
