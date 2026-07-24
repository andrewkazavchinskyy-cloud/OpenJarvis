"""Allowlisted argv execution constrained to the Jarvis workspace."""

from __future__ import annotations

import asyncio
import os
import shutil
from pathlib import Path
from typing import Any, Iterable

from openjarvis.core.registry import ToolRegistry
from openjarvis.core.types import ToolResult
from openjarvis.tools._stubs import BaseTool, ToolSpec

_DEFAULT_ROOT = "~/JarvisWorkspace"
_ALLOWED_EXECUTABLES = frozenset({"git", "bun", "uv", "python3", "cargo", "open"})
_ALLOWED_GIT_SUBCOMMANDS = frozenset(
    {
        "add",
        "branch",
        "commit",
        "diff",
        "grep",
        "log",
        "ls-files",
        "rev-parse",
        "show",
        "status",
    }
)
_MAX_TIMEOUT = 300
_MAX_OUTPUT_BYTES = 102_400


@ToolRegistry.register("workspace_exec")
class WorkspaceExecTool(BaseTool):
    """Execute an argv array without shell parsing inside approved roots."""

    tool_id = "workspace_exec"

    def __init__(
        self,
        *,
        workspace: str = _DEFAULT_ROOT,
        allowed_roots: Iterable[str] | None = None,
        allowed_executables: Iterable[str] | None = None,
    ) -> None:
        roots = [workspace, *(allowed_roots or [])]
        self._roots = tuple(Path(root).expanduser().resolve() for root in roots)
        self._executables = frozenset(allowed_executables or _ALLOWED_EXECUTABLES)

    @property
    def spec(self) -> ToolSpec:
        return ToolSpec(
            name="workspace_exec",
            description=(
                "Run one allowlisted program in the Jarvis workspace. Arguments "
                "are an array and are never parsed by a shell."
            ),
            parameters={
                "type": "object",
                "properties": {
                    "argv": {
                        "type": "array",
                        "items": {"type": "string"},
                        "minItems": 1,
                        "description": "Executable followed by literal arguments.",
                    },
                    "cwd": {
                        "type": "string",
                        "description": "Working directory inside an approved root.",
                    },
                    "timeout": {
                        "type": "integer",
                        "minimum": 1,
                        "maximum": _MAX_TIMEOUT,
                    },
                },
                "required": ["argv"],
            },
            category="system",
            requires_confirmation=True,
            risk_level="medium",
            timeout_seconds=300.0,
            required_capabilities=["code:execute"],
        )

    def execute(self, **params: Any) -> ToolResult:
        argv = params.get("argv")
        if not isinstance(argv, list) or not argv:
            return self._denied("argv must be a non-empty array of strings")
        if any(not isinstance(arg, str) or "\x00" in arg for arg in argv):
            return self._denied("argv must contain only valid strings")

        executable = argv[0]
        if "/" in executable or executable not in self._executables:
            return self._denied(f"executable is not allowlisted: {executable}")
        executable_path = shutil.which(executable)
        if executable_path is None:
            return self._denied(
                f"allowlisted executable is not installed: {executable}"
            )

        cwd_value = params.get("cwd") or str(self._roots[0])
        cwd = Path(str(cwd_value)).expanduser().resolve()
        if not cwd.is_dir() or not self._inside_roots(cwd):
            return self._denied("cwd is outside the approved workspace roots")

        validation_error = self._validate_arguments(executable, argv[1:], cwd)
        if validation_error:
            return self._denied(validation_error)

        try:
            timeout = max(1, min(_MAX_TIMEOUT, int(params.get("timeout", 30))))
        except (TypeError, ValueError):
            timeout = 30

        try:
            return asyncio.run(
                self._run(
                    executable_path,
                    argv[1:],
                    cwd=cwd,
                    timeout=timeout,
                )
            )
        except asyncio.TimeoutError:
            return ToolResult(
                tool_name=self.tool_id,
                content=f"Command timed out after {timeout} seconds.",
                success=False,
            )
        except (OSError, ValueError) as exc:
            return ToolResult(
                tool_name=self.tool_id,
                content=f"Execution failed: {type(exc).__name__}",
                success=False,
            )

    async def _run(
        self,
        executable: str,
        args: list[str],
        *,
        cwd: Path,
        timeout: int,
    ) -> ToolResult:
        process = await asyncio.create_subprocess_exec(
            executable,
            *args,
            cwd=str(cwd),
            env=_minimal_environment(),
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
        try:
            stdout_bytes, stderr_bytes = await asyncio.wait_for(
                process.communicate(), timeout=timeout
            )
        except asyncio.TimeoutError:
            process.kill()
            await process.wait()
            raise

        stdout = _truncate(stdout_bytes.decode("utf-8", errors="replace"))
        stderr = _truncate(stderr_bytes.decode("utf-8", errors="replace"))
        sections: list[str] = []
        if stdout:
            sections.append(f"=== STDOUT ===\n{stdout}")
        if stderr:
            sections.append(f"=== STDERR ===\n{stderr}")
        return ToolResult(
            tool_name=self.tool_id,
            content="\n".join(sections) or "(no output)",
            success=process.returncode == 0,
            metadata={
                "returncode": process.returncode,
                "cwd": str(cwd),
            },
        )

    def _validate_arguments(
        self, executable: str, args: list[str], cwd: Path
    ) -> str | None:
        if executable == "git":
            subcommand = next((arg for arg in args if not arg.startswith("-")), "")
            if subcommand not in _ALLOWED_GIT_SUBCOMMANDS:
                return f"git subcommand is not allowlisted: {subcommand or '(missing)'}"
            forbidden_prefixes = ("-C", "--git-dir", "--work-tree", "--exec-path")
            if any(arg == "-C" or arg.startswith(forbidden_prefixes) for arg in args):
                return "git path-redirection flags are not allowed"
        if executable == "open":
            targets = [arg for arg in args if not arg.startswith("-")]
            if not targets:
                return "open requires a path inside an approved root"
            for target in targets:
                if "://" in target:
                    return "open URLs are not allowed by workspace_exec"
                path = (
                    (cwd / target).resolve()
                    if not Path(target).is_absolute()
                    else Path(target).resolve()
                )
                if not self._inside_roots(path):
                    return "open target is outside approved workspace roots"
        return None

    def _inside_roots(self, path: Path) -> bool:
        return any(path == root or path.is_relative_to(root) for root in self._roots)

    @staticmethod
    def _denied(message: str) -> ToolResult:
        return ToolResult(
            tool_name="workspace_exec",
            content=f"Workspace policy denied execution: {message}.",
            success=False,
        )


def _minimal_environment() -> dict[str, str]:
    allowed = ("PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "TMPDIR")
    return {key: os.environ[key] for key in allowed if key in os.environ}


def _truncate(text: str) -> str:
    if len(text) <= _MAX_OUTPUT_BYTES:
        return text
    return text[:_MAX_OUTPUT_BYTES] + "\n... (output truncated)"


__all__ = ["WorkspaceExecTool"]
