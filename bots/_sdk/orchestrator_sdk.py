from __future__ import annotations
# Protocolo 1 (somente stdout). O painel do protocolo 2 existe so no SDK AutoHotkey.

import json
import os
import sys
import urllib.request


def _env(name: str, default: str = "") -> str:
    return str(os.environ.get(name, default) or default)


def bot_id() -> str:
    return _env("ORCHESTRATOR_BOT_ID", "unknown")


def execution_id() -> str:
    return _env("ORCHESTRATOR_EXECUTION_ID", "0")


def api_base() -> str:
    return _env("ORCHESTRATOR_API", "http://127.0.0.1:8471")


def emit_heartbeat(status: str = "alive", detail: dict | None = None) -> None:
    payload = {"status": status}
    if detail:
        payload.update(detail)
    line = "ORCH_HEARTBEAT " + json.dumps(payload, ensure_ascii=False)
    sys.stdout.write(line + "\n")
    sys.stdout.flush()
    base = api_base()
    bid = bot_id()
    try:
        req = urllib.request.Request(
            base + "/api/heartbeats",
            data=json.dumps({"bot_id": bid, "status": status, "detail": detail or {}}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=2) as _:
            pass
    except Exception:
        pass


def log(level: str, message: str, data: dict | None = None) -> None:
    line = "ORCH_LOG " + json.dumps({"level": level, "message": message, "data": data or {}}, ensure_ascii=False)
    sys.stdout.write(line + "\n")
    sys.stdout.flush()


def info(message: str, data: dict | None = None) -> None:
    log("INFO", message, data)


def warn(message: str, data: dict | None = None) -> None:
    log("WARN", message, data)


def error(message: str, data: dict | None = None) -> None:
    log("ERROR", message, data)


def state_set(key: str, value: dict | list | str | int | float | bool | None) -> None:
    line = "ORCH_STATE_SET " + json.dumps({"key": key, "value": value}, ensure_ascii=False)
    sys.stdout.write(line + "\n")
    sys.stdout.flush()
    base = api_base()
    bid = bot_id()
    try:
        req = urllib.request.Request(
            base + "/api/bot-state/" + bid + "/" + str(key),
            data=json.dumps({"value": value}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="PUT",
        )
        with urllib.request.urlopen(req, timeout=2) as _:
            pass
    except Exception:
        pass


def state_get(key: str):
    base = api_base()
    bid = bot_id()
    try:
        with urllib.request.urlopen(base + "/api/bot-state/" + bid + "/" + str(key), timeout=2) as resp:
            body = json.loads(resp.read().decode("utf-8"))
            return body.get("value")
    except Exception:
        return None
