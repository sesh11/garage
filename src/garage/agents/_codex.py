"""One interactive Codex turn, run under the detached supervisor using only the standard library."""

from __future__ import annotations
import sys
import json
import uuid
import queue
import threading
import subprocess
from typing import IO, Any
from pathlib import Path


MODES = ("never", "read-only", "auto", "auto-review", "full-access")
COMMAND = "item/commandExecution/requestApproval"
FILES = "item/fileChange/requestApproval"
PERMISSIONS = "item/permissions/requestApproval"
Message = dict[str, Any]


def decisions(method: str, params: Message) -> dict[str, Message]:
    """Build replies exclusively from Codex's proposed choices, never from client-supplied rules."""
    if method == PERMISSIONS:
        return {
            "turn": {"permissions": params["permissions"], "scope": "turn"},
            "session": {"permissions": params["permissions"], "scope": "session"},
            "decline": {"permissions": {}},
        }
    choices: Message = {"once": "accept", "session": "acceptForSession", "decline": "decline", "cancel": "cancel"}
    if method == COMMAND:
        if prefix := params.get("proposedExecpolicyAmendment"):
            choices["always"] = {"acceptWithExecpolicyAmendment": {"execpolicy_amendment": prefix}}
        for rule in params.get("proposedNetworkPolicyAmendments") or []:
            if rule.get("action") in ("allow", "deny"):
                choices[rule["action"] + "-host"] = {"applyNetworkPolicyAmendment": {"network_policy_amendment": rule}}
    offered = params.get("availableDecisions")
    return {k: {"decision": v} for k, v in choices.items() if offered is None or v in offered}


class Turn:
    """Translate app-server messages into Garage events and per-request decision files."""

    def __init__(self, directory: Path, config: Message, stdin: IO[str]) -> None:
        """Start with no authority shared across runs."""
        self.directory = directory
        self.config = config
        self.stdin = stdin
        self.thread: str | None = None
        self.turn: str | None = None
        self.items: dict[str, Message] = {}
        self.pending: dict[int | str, tuple[Path, dict[str, Message]]] = {}
        self.output: str | None = None

    def send(self, **message: Any) -> None:
        """Send a single JSON-RPC message over stdio."""
        print(json.dumps(message), file=self.stdin, flush=True)

    def clear(self, key: int | str) -> None:
        """Withdraw a request once the server resolves it."""
        if entry := self.pending.pop(key, None):
            entry[0].unlink(missing_ok=True)

    def answer(self) -> None:
        """Send replies for prompts a client has atomically renamed to its selected decision."""
        for key, (path, options) in list(self.pending.items()):
            if path.exists():
                continue
            for choice, response in options.items():
                if path.with_suffix("." + choice).exists():
                    self.send(id=key, result=response)
                    self.clear(key)
                    break

    def request(self, key: int | str, method: str, params: Message) -> None:
        """Expose only approvals for this live thread and turn, failing closed for unknown requests."""
        if (
            method not in (COMMAND, FILES, PERMISSIONS)
            or not self.thread
            or params.get("threadId") != self.thread
            or not self.turn
            or params.get("turnId") != self.turn
            or key in self.pending
        ):
            self.send(id=key, error={"code": -32601, "message": "Unsupported or unrelated request"})
            return
        options = decisions(method, params)
        if not options:
            self.send(id=key, error={"code": -32602, "message": "No supported decisions"})
            return
        item = self.items.get(params["itemId"], {})
        details = {**item, **{k: v for k, v in params.items() if v is not None}}
        path = self.directory / "approvals" / (uuid.uuid4().hex + ".pending")
        path.parent.mkdir(exist_ok=True)
        temp = path.with_suffix(".tmp")
        temp.write_text(json.dumps({"id": path.stem, "method": method, "details": details, "choices": list(options)}))
        temp.replace(path)
        self.pending[key] = (path, options)

    def receive(self, message: Message) -> bool:
        """Handle a server event or response and return whether the turn completed successfully."""
        method = message.get("method")
        params = message.get("params", {})
        if method and "id" in message:
            self.request(message["id"], method, params)
        elif not method:
            if "error" in message:
                raise RuntimeError(message["error"].get("message"))
            result = message["result"]
            if message["id"] == 1:
                self.send(method="initialized", params={})
                mode = self.config["codex_mode"]
                self.send(
                    id=2,
                    method="thread/start",
                    params={
                        "cwd": self.config["worktree"],
                        "model": self.config.get("model"),
                        "sandbox": "read-only" if mode == "read-only" else "workspace-write",
                        "approvalPolicy": "on-request",
                        "approvalsReviewer": "auto_review" if mode == "auto-review" else "user",
                    },
                )
            elif message["id"] == 2:
                self.thread = result["thread"]["id"]
                print(json.dumps({"type": "thread.started", "thread_id": self.thread}), flush=True)
                self.send(
                    id=3,
                    method="turn/start",
                    params={
                        "threadId": self.thread,
                        "outputSchema": json.loads((self.directory / "schema.json").read_text()),
                        "input": [{"type": "text", "text": (self.directory / "prompt.txt").read_text()}],
                    },
                )
            elif message["id"] == 3:
                self.turn = result["turn"]["id"]
        elif not self.thread or params.get("threadId") != self.thread:
            return False
        elif method == "turn/started":
            self.turn = params["turn"]["id"]
        elif method == "serverRequest/resolved":
            self.clear(params["requestId"])
        elif method == "turn/completed" and params["turn"]["id"] == self.turn:
            turn = params["turn"]
            if turn["status"] != "completed" or not self.output:
                raise RuntimeError(turn.get("error") or "Codex turn ended without a result")
            (self.directory / "result.json").write_text(self.output)
            return True
        elif params.get("turnId") == self.turn and method in ("item/started", "item/completed"):
            item = params["item"]
            if method == "item/started" and item["type"] in ("fileChange", "commandExecution"):
                self.items[item["id"]] = {k: item[k] for k in ("command", "cwd", "changes") if k in item}
            if method == "item/completed":
                self.items.pop(item["id"], None)
                if item["type"] == "agentMessage":
                    self.output = item["text"]
        return False


def main(directory: Path) -> None:
    """Keep reading notifications while one or more decisions are outstanding."""
    config = json.loads((directory / "run.json").read_text())
    process = subprocess.Popen(config["command"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    assert process.stdin and process.stdout
    turn = Turn(directory, config, process.stdin)
    lines: queue.Queue[str | None] = queue.Queue()

    def read(stream: IO[str]) -> None:
        try:
            for line in stream:
                lines.put(line)
        finally:
            lines.put(None)

    threading.Thread(target=read, args=(process.stdout,), daemon=True).start()
    try:
        turn.send(id=1, method="initialize", params={"clientInfo": {"name": "garage", "version": "0.1.0"}})
        while True:
            turn.answer()
            try:
                line = lines.get(timeout=0.1 if turn.pending else None)
            except queue.Empty:
                continue
            if line is None:
                raise RuntimeError("Codex app-server stopped before completing the turn")
            message = json.loads(line)
            if message.get("method") in (
                "turn/started",
                "turn/completed",
                "item/started",
                "item/completed",
                "item/autoApprovalReview/started",
                "item/autoApprovalReview/completed",
            ):
                print(line, end="", flush=True)
            if turn.receive(message):
                break
    finally:
        for key in list(turn.pending):
            turn.clear(key)
        process.stdin.close()
        try:
            process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


if __name__ == "__main__":
    main(Path(sys.argv[1]))
