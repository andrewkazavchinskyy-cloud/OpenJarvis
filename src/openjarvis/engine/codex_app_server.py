"""Official Codex app-server inference engine.

The engine speaks the versioned JSON-RPC/JSONL protocol exposed by the
installed ``codex`` CLI. ChatGPT OAuth remains entirely inside that process;
OpenJarvis never reads or copies Codex credential files.
"""

from __future__ import annotations

import asyncio
import json
import os
import queue
import shutil
import subprocess
import threading
import time
from collections.abc import AsyncIterator, Callable, Sequence
from pathlib import Path
from typing import Any

from openjarvis.core.registry import EngineRegistry
from openjarvis.core.types import Message, Role, ToolCall
from openjarvis.engine._base import EngineConnectionError, estimate_prompt_tokens
from openjarvis.engine._stubs import InferenceEngine, StreamChunk

_PROTOCOL_CLIENT_NAME = "openjarvis"
_PROTOCOL_CLIENT_VERSION = "1"
_DEFAULT_WORKSPACE = "~/JarvisWorkspace"
_DENIED_V2_APPROVALS = {
    "item/commandExecution/requestApproval",
    "item/fileChange/requestApproval",
}
_DENIED_LEGACY_APPROVALS = {"applyPatchApproval", "execCommandApproval"}


class CodexAppServerError(EngineConnectionError):
    """A transport or JSON-RPC failure from the official app-server."""


class _JsonRpcProcess:
    """Thread-safe JSONL transport around one long-lived app-server process."""

    def __init__(
        self,
        command: list[str],
        *,
        idle_timeout_seconds: float,
        request_timeout_seconds: float,
        popen_factory: Callable[..., subprocess.Popen[str]] = subprocess.Popen,
    ) -> None:
        self._command = command
        self._idle_timeout = max(0.0, idle_timeout_seconds)
        self._request_timeout = max(1.0, request_timeout_seconds)
        self._popen_factory = popen_factory
        self._process: subprocess.Popen[str] | None = None
        self._reader: threading.Thread | None = None
        self._next_id = 1
        self._pending: dict[int | str, queue.Queue[dict[str, Any]]] = {}
        self._state_lock = threading.RLock()
        self._start_lock = threading.Lock()
        self._write_lock = threading.Lock()
        self._turn_lock = threading.Lock()
        self._idle_timer: threading.Timer | None = None
        self._active_notification_handler: Callable[[dict[str, Any]], None] | None = (
            None
        )
        self._active_tool_executor: Any = None
        self._last_activity = 0.0
        self._closing = False

    @property
    def running(self) -> bool:
        with self._state_lock:
            return self._process is not None and self._process.poll() is None

    def request(
        self,
        method: str,
        params: dict[str, Any] | None = None,
        *,
        timeout: float | None = None,
    ) -> dict[str, Any]:
        self.start()
        return self._request_started(method, params or {}, timeout=timeout)

    def notify(self, method: str, params: dict[str, Any] | None = None) -> None:
        self.start()
        self._send({"method": method, "params": params or {}})

    def start(self) -> None:
        with self._start_lock:
            with self._state_lock:
                if self._process is not None and self._process.poll() is None:
                    return
                self._cancel_idle_timer_locked()
                self._closing = False
                try:
                    self._process = self._popen_factory(
                        self._command,
                        stdin=subprocess.PIPE,
                        stdout=subprocess.PIPE,
                        stderr=subprocess.DEVNULL,
                        text=True,
                        bufsize=1,
                        env=_sanitized_environment(),
                    )
                except (FileNotFoundError, OSError) as exc:
                    self._process = None
                    raise CodexAppServerError(
                        f"Unable to start official Codex app-server: {exc}"
                    ) from exc
                self._reader = threading.Thread(
                    target=self._read_loop,
                    name="codex-app-server-jsonl",
                    daemon=True,
                )
                self._reader.start()

            try:
                self._request_started(
                    "initialize",
                    {
                        "clientInfo": {
                            "name": _PROTOCOL_CLIENT_NAME,
                            "title": "OpenJarvis",
                            "version": _PROTOCOL_CLIENT_VERSION,
                        },
                        "capabilities": {"experimentalApi": True},
                    },
                )
                self._send({"method": "initialized", "params": {}})
            except Exception:
                with self._state_lock:
                    self._terminate_locked()
                raise
            with self._state_lock:
                self._touch_locked()

    def run_turn(
        self,
        *,
        messages: Sequence[Message],
        model: str,
        cwd: str,
        sandbox: str,
        approval_policy: str,
        tools: list[dict[str, Any]],
        tool_executor: Any = None,
        on_delta: Callable[[str], None] | None = None,
        turn_timeout_seconds: float,
    ) -> dict[str, Any]:
        with self._turn_lock:
            self.start()
            completed = threading.Event()
            state: dict[str, Any] = {
                "deltas": [],
                "turn": None,
                "error": None,
                "thread_id": None,
                "turn_id": None,
            }

            def handle_notification(message: dict[str, Any]) -> None:
                method = message.get("method", "")
                params = message.get("params") or {}
                if method == "item/agentMessage/delta":
                    delta = params.get("delta")
                    if isinstance(delta, str):
                        state["deltas"].append(delta)
                        if on_delta is not None:
                            on_delta(delta)
                elif method == "turn/completed":
                    turn = params.get("turn") or {}
                    if not state["turn_id"] or turn.get("id") == state["turn_id"]:
                        state["turn"] = turn
                        completed.set()
                elif method in {"error", "_transport/error"}:
                    state["error"] = _rpc_error_text(params)
                    if method == "_transport/error" or not params.get(
                        "willRetry", False
                    ):
                        completed.set()

            self._active_notification_handler = handle_notification
            self._active_tool_executor = tool_executor
            try:
                system_text, input_text = _messages_to_codex_input(messages)
                thread_params: dict[str, Any] = {
                    "cwd": cwd,
                    "sandbox": sandbox,
                    "approvalPolicy": approval_policy,
                    "approvalsReviewer": "user",
                    "dynamicTools": tools or None,
                    "ephemeral": True,
                    "runtimeWorkspaceRoots": [cwd],
                }
                if system_text:
                    thread_params["developerInstructions"] = system_text
                if model:
                    thread_params["model"] = model

                thread_response = self._request_started("thread/start", thread_params)
                thread = thread_response.get("thread") or {}
                thread_id = thread.get("id")
                if not isinstance(thread_id, str) or not thread_id:
                    raise CodexAppServerError(
                        "Codex app-server returned no thread id from thread/start"
                    )
                state["thread_id"] = thread_id

                turn_response = self._request_started(
                    "turn/start",
                    {
                        "threadId": thread_id,
                        "input": [{"type": "text", "text": input_text}],
                    },
                )
                turn_id = (turn_response.get("turn") or {}).get("id")
                if not isinstance(turn_id, str) or not turn_id:
                    raise CodexAppServerError(
                        "Codex app-server returned no turn id from turn/start"
                    )
                state["turn_id"] = turn_id

                if not completed.wait(max(1.0, turn_timeout_seconds)):
                    self.interrupt(thread_id, turn_id)
                    raise CodexAppServerError(
                        f"Codex turn timed out after {turn_timeout_seconds:.0f} seconds"
                    )
                if state["error"]:
                    raise CodexAppServerError(_friendly_codex_error(state["error"]))

                turn = state["turn"] or {}
                if turn.get("status") == "failed":
                    error = turn.get("error") or {}
                    raise CodexAppServerError(
                        _friendly_codex_error(_rpc_error_text(error))
                    )
                content = "".join(state["deltas"])
                if not content:
                    content = _final_agent_text(turn)
                return {
                    "content": content,
                    "turn": turn,
                    "thread_id": thread_id,
                    "turn_id": turn_id,
                }
            finally:
                self._active_notification_handler = None
                self._active_tool_executor = None
                with self._state_lock:
                    self._touch_locked()
                    self._schedule_idle_shutdown_locked()

    def interrupt(self, thread_id: str, turn_id: str) -> None:
        try:
            self.request(
                "turn/interrupt",
                {"threadId": thread_id, "turnId": turn_id},
                timeout=5.0,
            )
        except EngineConnectionError:
            pass

    def close(self) -> None:
        with self._state_lock:
            self._closing = True
            self._cancel_idle_timer_locked()
            self._terminate_locked()

    def _request_started(
        self,
        method: str,
        params: dict[str, Any],
        *,
        timeout: float | None = None,
    ) -> dict[str, Any]:
        with self._state_lock:
            request_id = self._next_id
            self._next_id += 1
            response_queue: queue.Queue[dict[str, Any]] = queue.Queue(maxsize=1)
            self._pending[request_id] = response_queue
            self._touch_locked()
        try:
            self._send({"id": request_id, "method": method, "params": params})
            try:
                response = response_queue.get(
                    timeout=timeout if timeout is not None else self._request_timeout
                )
            except queue.Empty as exc:
                raise CodexAppServerError(
                    f"Codex app-server request timed out: {method}"
                ) from exc
        finally:
            with self._state_lock:
                self._pending.pop(request_id, None)
        if "error" in response:
            raise CodexAppServerError(
                _friendly_codex_error(_rpc_error_text(response["error"]))
            )
        result = response.get("result")
        return result if isinstance(result, dict) else {}

    def _send(self, message: dict[str, Any]) -> None:
        payload = json.dumps(message, ensure_ascii=False, separators=(",", ":"))
        with self._write_lock:
            process = self._process
            if process is None or process.poll() is not None or process.stdin is None:
                raise CodexAppServerError("Codex app-server is not running")
            try:
                process.stdin.write(payload + "\n")
                process.stdin.flush()
            except (BrokenPipeError, OSError) as exc:
                raise CodexAppServerError(
                    "Codex app-server closed its JSONL input"
                ) from exc

    def _read_loop(self) -> None:
        process = self._process
        stdout = process.stdout if process is not None else None
        if stdout is None:
            self._fail_transport("Codex app-server has no stdout pipe")
            return
        try:
            for line in stdout:
                try:
                    message = json.loads(line)
                except json.JSONDecodeError:
                    self._notify_active(
                        {
                            "method": "_transport/error",
                            "params": {
                                "message": "Malformed JSONL from Codex app-server"
                            },
                        }
                    )
                    continue
                if not isinstance(message, dict):
                    continue
                message_id = message.get("id")
                if message_id is not None and (
                    "result" in message or "error" in message
                ):
                    with self._state_lock:
                        pending = self._pending.get(message_id)
                    if pending is not None:
                        pending.put(message)
                elif message_id is not None and isinstance(message.get("method"), str):
                    threading.Thread(
                        target=self._handle_server_request,
                        args=(message,),
                        name="codex-app-server-request",
                        daemon=True,
                    ).start()
                elif isinstance(message.get("method"), str):
                    self._notify_active(message)
        except (OSError, ValueError):
            pass
        finally:
            if not self._closing:
                self._fail_transport("Codex app-server exited unexpectedly")

    def _handle_server_request(self, message: dict[str, Any]) -> None:
        request_id = message["id"]
        method = message.get("method", "")
        params = message.get("params") or {}
        try:
            if method == "item/tool/call":
                result = self._execute_dynamic_tool(params)
            elif method in _DENIED_V2_APPROVALS:
                result = {"decision": "decline"}
            elif method in _DENIED_LEGACY_APPROVALS:
                result = {"decision": "denied"}
            elif method == "currentTime/read":
                result = {"currentTimeAt": int(time.time())}
            else:
                self._send(
                    {
                        "id": request_id,
                        "error": {
                            "code": -32601,
                            "message": f"Client method not supported: {method}",
                        },
                    }
                )
                return
            self._send({"id": request_id, "result": result})
        except Exception as exc:  # never expose parameters or credentials
            self._send(
                {
                    "id": request_id,
                    "error": {
                        "code": -32000,
                        "message": (
                            "OpenJarvis tool handling failed: "
                            f"{type(exc).__name__}"
                        ),
                    },
                }
            )

    def _execute_dynamic_tool(self, params: dict[str, Any]) -> dict[str, Any]:
        executor = self._active_tool_executor
        tool_name = params.get("tool", "")
        call_id = params.get("callId", "")
        arguments = params.get("arguments", {})
        if executor is None:
            return {
                "success": False,
                "contentItems": [
                    {
                        "type": "inputText",
                        "text": "Tool execution is unavailable for this session.",
                    }
                ],
            }
        encoded_arguments = (
            arguments if isinstance(arguments, str) else json.dumps(arguments)
        )
        result = executor.execute(
            ToolCall(id=str(call_id), name=str(tool_name), arguments=encoded_arguments)
        )
        return {
            "success": bool(result.success),
            "contentItems": [{"type": "inputText", "text": str(result.content)}],
        }

    def _notify_active(self, message: dict[str, Any]) -> None:
        handler = self._active_notification_handler
        if handler is not None:
            handler(message)

    def _fail_transport(self, message: str) -> None:
        error = {"error": {"code": -32001, "message": message}}
        with self._state_lock:
            pending = list(self._pending.values())
        for response_queue in pending:
            try:
                response_queue.put_nowait(error)
            except queue.Full:
                pass
        self._notify_active(
            {"method": "_transport/error", "params": {"message": message}}
        )

    def _touch_locked(self) -> None:
        self._last_activity = time.monotonic()

    def _schedule_idle_shutdown_locked(self) -> None:
        self._cancel_idle_timer_locked()
        if self._idle_timeout <= 0 or self._process is None:
            return
        expected_activity = self._last_activity

        def stop_if_idle() -> None:
            with self._state_lock:
                if self._last_activity != expected_activity:
                    return
                if self._active_notification_handler is not None:
                    return
                self._terminate_locked()

        self._idle_timer = threading.Timer(self._idle_timeout, stop_if_idle)
        self._idle_timer.daemon = True
        self._idle_timer.start()

    def _cancel_idle_timer_locked(self) -> None:
        if self._idle_timer is not None:
            self._idle_timer.cancel()
            self._idle_timer = None

    def _terminate_locked(self) -> None:
        process = self._process
        self._process = None
        if process is None:
            return
        if process.stdin is not None:
            try:
                process.stdin.close()
            except OSError:
                pass
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=3.0)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=2.0)


def _sanitized_environment() -> dict[str, str]:
    """Return the minimal environment needed by Codex without API secrets."""
    allowed = ("PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "TERM", "TMPDIR")
    return {key: os.environ[key] for key in allowed if key in os.environ}


def _messages_to_codex_input(messages: Sequence[Message]) -> tuple[str, str]:
    system_parts: list[str] = []
    transcript: list[str] = []
    for message in messages:
        if message.role == Role.SYSTEM:
            if message.text:
                system_parts.append(message.text)
            continue
        if message.role == Role.TOOL:
            label = f"tool:{message.name or message.tool_call_id or 'result'}"
        else:
            label = message.role.value
        transcript.append(f"[{label}]\n{message.text}")
        for tool_call in message.tool_calls or []:
            transcript.append(
                f"[assistant tool call {tool_call.name}]\n{tool_call.arguments}"
            )
    input_text = "\n\n".join(transcript).strip()
    return "\n\n".join(system_parts).strip(), input_text or "Continue."


def _dynamic_tools(openai_tools: Any) -> list[dict[str, Any]]:
    if not isinstance(openai_tools, list):
        return []
    converted: list[dict[str, Any]] = []
    for item in openai_tools:
        if not isinstance(item, dict):
            continue
        function = item.get("function") if item.get("type") == "function" else item
        if not isinstance(function, dict) or not function.get("name"):
            continue
        converted.append(
            {
                "type": "function",
                "name": str(function["name"]),
                "description": str(function.get("description", "")),
                "inputSchema": function.get("parameters")
                or {
                    "type": "object",
                    "properties": {},
                },
            }
        )
    return converted


def _model_names(response: dict[str, Any]) -> tuple[list[str], str | None]:
    models = response.get("data") or []
    names: list[str] = []
    default: str | None = None
    for item in models:
        if not isinstance(item, dict) or item.get("hidden"):
            continue
        name = item.get("model") or item.get("id")
        if not isinstance(name, str) or not name:
            continue
        names.append(name)
        if item.get("isDefault"):
            default = name
    if default and default in names:
        names.remove(default)
        names.insert(0, default)
    return names, response.get("nextCursor")


def _final_agent_text(turn: dict[str, Any]) -> str:
    texts = [
        item.get("text", "")
        for item in turn.get("items", [])
        if isinstance(item, dict) and item.get("type") == "agentMessage"
    ]
    return "".join(text for text in texts if isinstance(text, str))


def _rpc_error_text(error: Any) -> str:
    if isinstance(error, str):
        return error
    if not isinstance(error, dict):
        return "Unknown Codex app-server error"
    message = error.get("message")
    if isinstance(message, str) and message:
        return message
    nested = error.get("error")
    if isinstance(nested, dict):
        return _rpc_error_text(nested)
    return json.dumps(error, ensure_ascii=False, sort_keys=True)


def _friendly_codex_error(message: str) -> str:
    lower = message.lower()
    if "usage" in lower and ("limit" in lower or "quota" in lower):
        return (
            "ChatGPT Pro/Codex usage limit reached. OpenJarvis will not fall back "
            "to an OpenAI API key; wait for the subscription limit to reset."
        )
    if "unauthorized" in lower or "not logged in" in lower or "login" in lower:
        return "Codex is not authorized. Run `codex login` and try again."
    return message


@EngineRegistry.register("codex_app_server")
class CodexAppServerEngine(InferenceEngine):
    """Inference through the official ``codex app-server`` subprocess."""

    engine_id = "codex_app_server"
    is_cloud = True

    def __init__(
        self,
        *,
        binary: str = "codex",
        workspace: str = _DEFAULT_WORKSPACE,
        idle_timeout_seconds: float = 600.0,
        request_timeout_seconds: float = 30.0,
        turn_timeout_seconds: float = 600.0,
        sandbox: str = "read-only",
        approval_policy: str = "on-request",
        popen_factory: Callable[..., subprocess.Popen[str]] = subprocess.Popen,
    ) -> None:
        self._binary = binary
        self._workspace = str(Path(workspace).expanduser().resolve())
        self._turn_timeout = max(1.0, turn_timeout_seconds)
        self._sandbox = sandbox
        self._approval_policy = approval_policy
        self._client = _JsonRpcProcess(
            [binary, "app-server", "--listen", "stdio://"],
            idle_timeout_seconds=idle_timeout_seconds,
            request_timeout_seconds=request_timeout_seconds,
            popen_factory=popen_factory,
        )

    def generate(
        self,
        messages: Sequence[Message],
        *,
        model: str,
        temperature: float = 0.7,
        max_tokens: int = 1024,
        **kwargs: Any,
    ) -> dict[str, Any]:
        del temperature, max_tokens
        selected_model = model or self._default_model()
        result = self._client.run_turn(
            messages=messages,
            model=selected_model,
            cwd=self._workspace,
            sandbox=self._sandbox,
            approval_policy=self._approval_policy,
            tools=_dynamic_tools(kwargs.get("tools")),
            tool_executor=kwargs.get("tool_executor"),
            turn_timeout_seconds=self._turn_timeout,
        )
        return {
            "content": result["content"],
            "usage": {
                "prompt_tokens": estimate_prompt_tokens(messages),
                "completion_tokens": 0,
                "total_tokens": estimate_prompt_tokens(messages),
            },
            "finish_reason": "stop",
            "model": selected_model,
            "metadata": {
                "thread_id": result["thread_id"],
                "turn_id": result["turn_id"],
            },
        }

    async def stream(
        self,
        messages: Sequence[Message],
        *,
        model: str,
        temperature: float = 0.7,
        max_tokens: int = 1024,
        **kwargs: Any,
    ) -> AsyncIterator[str]:
        del temperature, max_tokens
        selected_model = model or await asyncio.to_thread(self._default_model)
        loop = asyncio.get_running_loop()
        deltas: asyncio.Queue[str | None] = asyncio.Queue()
        error: list[BaseException] = []

        def on_delta(delta: str) -> None:
            loop.call_soon_threadsafe(deltas.put_nowait, delta)

        def run() -> None:
            try:
                self._client.run_turn(
                    messages=messages,
                    model=selected_model,
                    cwd=self._workspace,
                    sandbox=self._sandbox,
                    approval_policy=self._approval_policy,
                    tools=_dynamic_tools(kwargs.get("tools")),
                    tool_executor=kwargs.get("tool_executor"),
                    on_delta=on_delta,
                    turn_timeout_seconds=self._turn_timeout,
                )
            except BaseException as exc:
                error.append(exc)
            finally:
                loop.call_soon_threadsafe(deltas.put_nowait, None)

        task = asyncio.create_task(asyncio.to_thread(run))
        try:
            while True:
                delta = await deltas.get()
                if delta is None:
                    break
                yield delta
            await task
            if error:
                raise error[0]
        finally:
            if not task.done():
                task.cancel()

    async def stream_full(
        self,
        messages: Sequence[Message],
        *,
        model: str,
        temperature: float = 0.7,
        max_tokens: int = 1024,
        **kwargs: Any,
    ) -> AsyncIterator[StreamChunk]:
        async for delta in self.stream(
            messages,
            model=model,
            temperature=temperature,
            max_tokens=max_tokens,
            **kwargs,
        ):
            yield StreamChunk(content=delta)
        yield StreamChunk(finish_reason="stop")

    def list_models(self) -> list[str]:
        names: list[str] = []
        cursor: str | None = None
        while True:
            response = self._client.request(
                "model/list",
                {"cursor": cursor, "includeHidden": False, "limit": 100},
            )
            page, cursor = _model_names(response)
            names.extend(name for name in page if name not in names)
            if not cursor:
                break
        return names

    def account(self) -> dict[str, Any]:
        """Return account metadata from the official process, never raw tokens."""
        response = self._client.request("account/read", {"refreshToken": False})
        account = response.get("account")
        return account if isinstance(account, dict) else {}

    def health(self) -> bool:
        return shutil.which(self._binary) is not None

    def can_serve(self, model: str) -> bool:
        return not model or model in self.list_models()

    def close(self) -> None:
        self._client.close()

    def _default_model(self) -> str:
        models = self.list_models()
        if not models:
            raise CodexAppServerError(
                "Codex app-server returned no available subscription models"
            )
        return models[0]


__all__ = ["CodexAppServerEngine", "CodexAppServerError"]
