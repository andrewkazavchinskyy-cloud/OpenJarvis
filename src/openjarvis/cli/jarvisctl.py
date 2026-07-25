"""Operational controls for the hardened on-demand Jarvis profile."""

from __future__ import annotations

import json
import os
import shutil
import signal
import stat
import subprocess
import time
from pathlib import Path
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

import click
from rich.console import Console
from rich.table import Table

from openjarvis.core.config import get_config_path, load_config
from openjarvis.core.paths import get_config_dir

console = Console()


@click.group()
def jarvisctl() -> None:
    """Inspect and control the local hardened Jarvis installation."""


@jarvisctl.command()
def status() -> None:
    """Show engine, authorization, server, and idle state."""
    config = load_config()
    table = Table(title="Jarvis status")
    table.add_column("Component")
    table.add_column("State")
    table.add_row("Engine", config.engine.default)
    table.add_row(
        "Workspace", str(Path(config.engine.codex_app_server.workspace).expanduser())
    )
    table.add_row("Server", _server_status(config))
    table.add_row(
        "Codex CLI", shutil.which(config.engine.codex_app_server.binary) or "missing"
    )

    engine = None
    try:
        from openjarvis.engine.codex_app_server import CodexAppServerEngine
        engine_cls: Any = CodexAppServerEngine

        engine = engine_cls(
            binary=config.engine.codex_app_server.binary,
            workspace=config.engine.codex_app_server.workspace,
            idle_timeout_seconds=0,
            request_timeout_seconds=config.engine.codex_app_server.request_timeout_seconds,
        )
        account = engine.account()
        models = engine.list_models()
        table.add_row(
            "ChatGPT authorization", "authorized" if account else "not authorized"
        )
        table.add_row("Subscription models", str(len(models)))
        table.add_row("Selected model", models[0] if models else "none")
    except Exception as exc:
        table.add_row("ChatGPT authorization", f"unavailable: {type(exc).__name__}")
    finally:
        if engine is not None:
            engine.close()
    console.print(table)


@jarvisctl.command()
def probe() -> None:
    """Probe the authenticated local API without displaying its credential."""
    config = load_config()
    key = _read_local_api_key()
    if not key:
        raise click.ClickException("No local API credential is configured")
    base = f"http://{config.server.host}:{config.server.port}"
    rows: list[tuple[str, str]] = []
    for path, collection in (
        ("/v1/models", "data"),
        ("/v1/connectors", "connectors"),
    ):
        request = Request(
            f"{base}{path}",
            headers={"Authorization": f"Bearer {key}"},
        )
        try:
            with urlopen(request, timeout=10) as response:
                payload = json.load(response)
                count = len(payload.get(collection, []))
                rows.append((path, f"HTTP {response.status}, {count} items"))
        except HTTPError as exc:
            rows.append((path, f"HTTP {exc.code}"))
        except (OSError, URLError, ValueError) as exc:
            rows.append((path, type(exc).__name__))

    table = Table(title="Jarvis authenticated API probe")
    table.add_column("Endpoint")
    table.add_column("Result")
    for path, result in rows:
        table.add_row(path, result)
    console.print(table)
    if not all(result.startswith("HTTP 200") for _, result in rows):
        raise click.ClickException("Authenticated API probe failed")


@jarvisctl.command()
def doctor() -> None:
    """Run security and runtime diagnostics without reading credentials."""
    config = load_config()
    checks: list[tuple[str, bool, str]] = []
    config_path = get_config_path()
    checks.append(("config exists", config_path.is_file(), str(config_path)))
    checks.append(
        ("config mode 0600", _mode(config_path) == 0o600, _mode_text(config_path))
    )
    checks.append(
        (
            "config directory 0700",
            _mode(get_config_dir()) == 0o700,
            _mode_text(get_config_dir()),
        )
    )
    checks.append(
        (
            "Codex CLI",
            shutil.which(config.engine.codex_app_server.binary) is not None,
            config.engine.codex_app_server.binary,
        )
    )
    workspace = Path(config.engine.codex_app_server.workspace).expanduser().resolve()
    checks.append(("workspace", workspace.is_dir(), str(workspace)))
    checks.append(
        (
            "localhost bind",
            config.server.host in {"127.0.0.1", "::1", "localhost"},
            config.server.host,
        )
    )
    checks.append(
        (
            "analytics disabled",
            not config.analytics.enabled,
            str(config.analytics.enabled),
        )
    )
    checks.append(
        (
            "telemetry disabled",
            not config.telemetry.enabled,
            str(config.telemetry.enabled),
        )
    )
    checks.append(
        ("traces disabled", not config.traces.enabled, str(config.traces.enabled))
    )
    checks.append(
        ("skills disabled", not config.skills.enabled, str(config.skills.enabled))
    )
    checks.append(
        (
            "memory disabled",
            not config.tools.storage.enabled,
            str(config.tools.storage.enabled),
        )
    )
    checks.append(
        (
            "generic shell absent",
            "shell_exec" not in _enabled_tools(config),
            ", ".join(_enabled_tools(config)),
        )
    )
    checks.append(
        (
            "model runtimes absent",
            not _model_runtime_pids(),
            ", ".join(_model_runtime_pids()) or "none",
        )
    )

    filevault = _command_output(["fdesetup", "status"])
    memory_safe = "FileVault is On" in filevault or not config.tools.storage.enabled
    checks.append(("memory encryption gate", memory_safe, filevault or "unknown"))

    table = Table(title="Jarvis doctor")
    table.add_column("Check")
    table.add_column("Result")
    table.add_column("Detail")
    for name, passed, detail in checks:
        table.add_row(name, "PASS" if passed else "FAIL", detail)
    console.print(table)
    if not all(passed for _, passed, _ in checks):
        raise click.ClickException("One or more diagnostics failed")


@jarvisctl.command()
def stop() -> None:
    """Stop only the OpenJarvis daemon recorded in its PID file."""
    pid_file = get_config_dir() / "server.pid"
    if not pid_file.exists():
        console.print("No managed OpenJarvis server is running.")
        return
    try:
        pid = int(pid_file.read_text(encoding="utf-8").strip())
    except (OSError, ValueError) as exc:
        raise click.ClickException("Invalid OpenJarvis PID file") from exc
    command = _command_output(["ps", "-p", str(pid), "-o", "command="])
    if "openjarvis" not in command:
        raise click.ClickException("PID file does not identify an OpenJarvis process")
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        pid_file.unlink(missing_ok=True)
        console.print("Removed stale OpenJarvis PID file.")
        return
    for _ in range(50):
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            break
        time.sleep(0.1)
    else:
        raise click.ClickException("OpenJarvis did not stop after SIGTERM")
    pid_file.unlink(missing_ok=True)
    console.print(f"Stopped OpenJarvis PID {pid}.")


@jarvisctl.command()
@click.option("--lines", "line_count", default=100, type=click.IntRange(1, 1000))
def logs(line_count: int) -> None:
    """Print redacted local server logs."""
    log_path = get_config_dir() / "server.log"
    if not log_path.exists():
        console.print("No server log exists.")
        return
    from openjarvis.security.audit import _redact_audit_text

    text = log_path.read_text(encoding="utf-8", errors="replace")
    for line in text.splitlines()[-line_count:]:
        click.echo(_redact_audit_text(line))


@jarvisctl.command()
def permissions() -> None:
    """List capability profiles without displaying credentials."""
    config = load_config()
    policy_path = Path(config.security.capabilities.policy_path).expanduser()
    if not policy_path.exists():
        raise click.ClickException(f"Capability policy not found: {policy_path}")
    data = json.loads(policy_path.read_text(encoding="utf-8"))
    table = Table(title="Jarvis capability profiles")
    table.add_column("Profile")
    table.add_column("Grants")
    table.add_column("Always denied")
    for agent in data.get("agents", []):
        grants = ", ".join(
            f"{grant.get('capability')}:{grant.get('pattern', '*')}"
            for grant in agent.get("grants", [])
        )
        table.add_row(
            str(agent.get("agent_id", "")),
            grants,
            ", ".join(agent.get("deny", [])),
        )
    console.print(table)


def _server_status(config: Any) -> str:
    config_dir = get_config_dir()
    pid_sources = (
        (config_dir / "server.pid", "daemon"),
        (config_dir / "desktop-server.pid", "desktop"),
    )
    stale = False
    for pid_file, owner in pid_sources:
        if not pid_file.exists():
            continue
        try:
            pid = int(pid_file.read_text(encoding="utf-8").strip())
            os.kill(pid, 0)
        except (OSError, ValueError):
            stale = True
            continue
        rss_kib = _command_output(["ps", "-o", "rss=", "-p", str(pid)])
        try:
            rss_mib = int(rss_kib.strip()) / 1024
            memory = f", RSS {rss_mib:.1f} MiB"
        except ValueError:
            memory = ""
        return (
            f"running ({owner}) PID {pid} on "
            f"{config.server.host}:{config.server.port}{memory}"
        )
    if stale:
        return "stopped (stale PID file)"
    return "stopped (on-demand)"


def _enabled_tools(config: Any) -> list[str]:
    raw = config.tools.enabled or config.agent.tools
    if isinstance(raw, list):
        return [str(item).strip() for item in raw if str(item).strip()]
    return [item.strip() for item in str(raw).split(",") if item.strip()]


def _mode(path: Path) -> int:
    try:
        return stat.S_IMODE(path.stat().st_mode)
    except OSError:
        return 0


def _mode_text(path: Path) -> str:
    mode = _mode(path)
    return oct(mode) if mode else "missing"


def _read_local_api_key() -> str:
    key = os.environ.get("OPENJARVIS_API_KEY", "").strip()
    if key:
        return key

    config_dir = get_config_dir()
    env_path = config_dir / "server.env"
    try:
        for raw_line in env_path.read_text(encoding="utf-8").splitlines():
            line = raw_line.strip()
            if line.startswith("export "):
                line = line.removeprefix("export ").strip()
            name, separator, value = line.partition("=")
            if separator and name.strip() == "OPENJARVIS_API_KEY":
                return value.strip().strip("\"'")
    except OSError:
        pass

    try:
        import tomllib

        with get_config_path().open("rb") as handle:
            raw = tomllib.load(handle)
        return str(raw.get("server", {}).get("auth", {}).get("api_key", "")).strip()
    except (OSError, ValueError):
        return ""


def _command_output(argv: list[str]) -> str:
    try:
        result = subprocess.run(
            argv,
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
    except (FileNotFoundError, subprocess.TimeoutExpired):
        return ""
    return (result.stdout or result.stderr).strip()


def _model_runtime_pids() -> list[str]:
    output = _command_output(["pgrep", "-afil", "ollama|mlx[_-]lm|vllm"])
    return [line for line in output.splitlines() if line.strip()]


def main() -> None:
    jarvisctl()


if __name__ == "__main__":
    main()
