"""Security contracts for workspace execution and tiered approvals."""

from __future__ import annotations

from pathlib import Path
from typing import Any

from openjarvis.core.types import ToolCall, ToolResult
from openjarvis.tools._stubs import BaseTool, ToolExecutor, ToolSpec
from openjarvis.tools.workspace_exec import WorkspaceExecTool


class _RiskTool(BaseTool):
    def __init__(self, level: str) -> None:
        self.level = level
        self.calls = 0
        self.tool_id = f"risk_{level}"

    @property
    def spec(self) -> ToolSpec:
        return ToolSpec(
            name=self.tool_id,
            description="risk test",
            risk_level=self.level,
        )

    def execute(self, **params: Any) -> ToolResult:
        self.calls += 1
        return ToolResult(tool_name=self.tool_id, content="ok")


def _call(tool: _RiskTool) -> ToolCall:
    return ToolCall(id="1", name=tool.tool_id, arguments="{}")


def test_four_permission_levels_and_always_deny() -> None:
    prompts: list[str] = []

    def allow(prompt: str) -> bool:
        prompts.append(prompt)
        return True

    trivial = _RiskTool("trivial")
    low = _RiskTool("low")
    medium = _RiskTool("medium")
    high = _RiskTool("high")
    denied = _RiskTool("deny")
    executor = ToolExecutor(
        [trivial, low, medium, high, denied],
        interactive=True,
        confirm_callback=allow,
    )

    assert executor.execute(_call(trivial)).success
    assert executor.execute(_call(low)).success
    assert executor.execute(_call(low)).success
    assert executor.execute(_call(medium)).success
    assert executor.execute(_call(medium)).success
    assert executor.execute(_call(high)).success
    assert executor.execute(_call(high)).success
    assert not executor.execute(_call(denied)).success

    assert sum("low-risk" in prompt for prompt in prompts) == 1
    assert sum("medium-risk" in prompt for prompt in prompts) == 2
    assert sum("high-risk" in prompt for prompt in prompts) == 2
    assert denied.calls == 0


def test_medium_ttl_grant_and_high_never_grant() -> None:
    medium = _RiskTool("medium")
    high = _RiskTool("high")
    executor = ToolExecutor([medium, high])
    assert executor.grant_for(medium.tool_id, 60)
    assert not executor.grant_for(high.tool_id, 60)
    assert executor.execute(_call(medium)).success
    assert not executor.execute(_call(high)).success


def test_workspace_exec_runs_argv_without_shell(tmp_path: Path) -> None:
    tool = WorkspaceExecTool(
        workspace=str(tmp_path),
        allowed_executables=["python3"],
    )
    result = tool.execute(argv=["python3", "--version"], cwd=str(tmp_path))
    assert result.success
    assert "Python" in result.content


def test_workspace_exec_rejects_shell_metacharacter_executable(tmp_path: Path) -> None:
    marker = tmp_path / "must-not-exist"
    tool = WorkspaceExecTool(
        workspace=str(tmp_path),
        allowed_executables=["python3"],
    )
    result = tool.execute(
        argv=["python3;touch", str(marker)],
        cwd=str(tmp_path),
    )
    assert not result.success
    assert not marker.exists()


def test_workspace_exec_rejects_outside_cwd(tmp_path: Path) -> None:
    workspace = tmp_path / "workspace"
    outside = tmp_path / "outside"
    workspace.mkdir()
    outside.mkdir()
    tool = WorkspaceExecTool(workspace=str(workspace))
    result = tool.execute(argv=["python3", "--version"], cwd=str(outside))
    assert not result.success
    assert "outside" in result.content


def test_workspace_exec_blocks_destructive_git_subcommand(tmp_path: Path) -> None:
    tool = WorkspaceExecTool(workspace=str(tmp_path), allowed_executables=["git"])
    result = tool.execute(argv=["git", "reset", "--hard"], cwd=str(tmp_path))
    assert not result.success
    assert "not allowlisted" in result.content
