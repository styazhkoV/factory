#!/usr/bin/env python3
"""Minimal zero-dependency MCP stdio server for local LLMs (Ollama / llama-server).

Exposes OpenAI-compatible chat, model listing, and embeddings endpoints as MCP tools.
All diagnostic logs are written strictly to stderr so stdout carries only JSON-RPC 2.0.
"""

from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.request
from typing import Any

# Ensure UTF-8 stdio on Windows regardless of console codepage.
if hasattr(sys.stdin, "reconfigure"):
    sys.stdin.reconfigure(encoding="utf-8")
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8")
if hasattr(sys.stderr, "reconfigure"):
    sys.stderr.reconfigure(encoding="utf-8")

LLM_BASE_URL = os.environ.get("LLM_BASE_URL", "http://localhost:11434/v1").rstrip("/")
LLM_DEFAULT_MODEL = os.environ.get("LLM_DEFAULT_MODEL", "").strip()
LLM_API_KEY = os.environ.get("LLM_API_KEY", "ollama")
LLM_TIMEOUT = float(os.environ.get("LLM_TIMEOUT", "180"))

EMBED_BASE_URL = os.environ.get("EMBED_BASE_URL", "http://localhost:8010/v1").rstrip("/")
EMBED_DEFAULT_MODEL = os.environ.get("EMBED_DEFAULT_MODEL", "").strip()
EMBED_API_KEY = os.environ.get("EMBED_API_KEY", "local")
EMBED_TIMEOUT = float(os.environ.get("EMBED_TIMEOUT", "60"))

SUPPORTED_PROTOCOL_VERSIONS = ("2025-03-26", "2024-11-05")


def log(msg: str) -> None:
    print(f"[local-llm-mcp] {msg}", file=sys.stderr, flush=True)


def http_json(
    url: str,
    method: str = "GET",
    payload: dict[str, Any] | None = None,
    api_key: str = "",
    timeout: float = 60.0,
) -> dict[str, Any]:
    data = json.dumps(payload, ensure_ascii=False).encode("utf-8") if payload is not None else None
    headers = {"Accept": "application/json"}
    if data is not None:
        headers["Content-Type"] = "application/json"
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"

    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8", errors="replace")
            return json.loads(raw) if raw.strip() else {}
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"HTTP {exc.code} from {url}: {body[:1000]}") from exc
    except urllib.error.URLError as exc:
        raise RuntimeError(f"Cannot reach {url}: {exc.reason}") from exc


def list_models(base_url: str, api_key: str, timeout: float = 15.0) -> list[str]:
    resp = http_json(f"{base_url}/models", method="GET", api_key=api_key, timeout=timeout)
    models = resp.get("data") or []
    return [m.get("id", "") for m in models if isinstance(m, dict) and m.get("id")]


def tool_list_models(args: dict[str, Any]) -> str:
    target = (args.get("target") or "llm").lower()
    if target == "embed":
        base_url, api_key = EMBED_BASE_URL, EMBED_API_KEY
    else:
        base_url, api_key = LLM_BASE_URL, LLM_API_KEY
    ids = list_models(base_url, api_key)
    return json.dumps({"base_url": base_url, "models": ids}, ensure_ascii=False, indent=2)


def tool_chat(args: dict[str, Any]) -> str:
    prompt = args.get("prompt")
    if not isinstance(prompt, str) or not prompt.strip():
        raise ValueError("Parameter 'prompt' must be a non-empty string.")

    model = (args.get("model") or LLM_DEFAULT_MODEL).strip()
    if not model:
        available = list_models(LLM_BASE_URL, LLM_API_KEY)
        if not available:
            raise RuntimeError(
                f"No model specified and no models found at {LLM_BASE_URL}/models. "
                "Set LLM_DEFAULT_MODEL or pull a model in Ollama (e.g. `ollama pull qwen2.5-coder:7b`)."
            )
        model = available[0]

    messages: list[dict[str, str]] = []
    system_prompt = args.get("system")
    if isinstance(system_prompt, str) and system_prompt.strip():
        messages.append({"role": "system", "content": system_prompt.strip()})
    messages.append({"role": "user", "content": prompt})

    payload: dict[str, Any] = {
        "model": model,
        "messages": messages,
        "stream": False,
    }
    if "temperature" in args and args["temperature"] is not None:
        payload["temperature"] = float(args["temperature"])
    if "max_tokens" in args and args["max_tokens"] is not None:
        payload["max_tokens"] = int(args["max_tokens"])

    resp = http_json(
        f"{LLM_BASE_URL}/chat/completions",
        method="POST",
        payload=payload,
        api_key=LLM_API_KEY,
        timeout=LLM_TIMEOUT,
    )
    choices = resp.get("choices") or []
    if not choices:
        raise RuntimeError(f"Empty response from {LLM_BASE_URL}: {json.dumps(resp)[:500]}")
    message = choices[0].get("message") or {}
    content = message.get("content", "")
    return content if isinstance(content, str) else json.dumps(content, ensure_ascii=False)


def tool_embed(args: dict[str, Any]) -> str:
    raw_input = args.get("input")
    if isinstance(raw_input, str):
        inputs: str | list[str] = raw_input
    elif isinstance(raw_input, list) and all(isinstance(x, str) for x in raw_input):
        inputs = raw_input
    else:
        raise ValueError("Parameter 'input' must be a string or an array of strings.")

    payload: dict[str, Any] = {"input": inputs}
    model = (args.get("model") or EMBED_DEFAULT_MODEL).strip()
    if model:
        payload["model"] = model

    resp = http_json(
        f"{EMBED_BASE_URL}/embeddings",
        method="POST",
        payload=payload,
        api_key=EMBED_API_KEY,
        timeout=EMBED_TIMEOUT,
    )
    data = resp.get("data") or []
    summary_only = bool(args.get("summary_only", False))
    if summary_only:
        summary = [
            {
                "index": item.get("index", idx),
                "dimensions": len(item.get("embedding") or []),
                "preview": (item.get("embedding") or [])[:5],
            }
            for idx, item in enumerate(data)
        ]
        return json.dumps(
            {"base_url": EMBED_BASE_URL, "count": len(summary), "embeddings": summary},
            ensure_ascii=False,
            indent=2,
        )
    return json.dumps(resp, ensure_ascii=False)


TOOLS: list[dict[str, Any]] = [
    {
        "name": "local_llm_list_models",
        "description": (
            "List models available on the local LLM server (Ollama / OpenAI-compatible) "
            "or the local embeddings server (llama-server)."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "target": {
                    "type": "string",
                    "enum": ["llm", "embed"],
                    "description": "Which server to query: 'llm' (default, LLM_BASE_URL) or 'embed' (EMBED_BASE_URL).",
                }
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "local_llm_chat",
        "description": (
            "Send a prompt to the local LLM (Ollama / OpenAI-compatible endpoint) and return its reply. "
            "Use for delegating local subtasks, drafts, summarization, or private text processing."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "prompt": {
                    "type": "string",
                    "description": "User prompt to send to the local model.",
                },
                "system": {
                    "type": "string",
                    "description": "Optional system instruction.",
                },
                "model": {
                    "type": "string",
                    "description": "Optional model name. Defaults to LLM_DEFAULT_MODEL or the first available model.",
                },
                "temperature": {
                    "type": "number",
                    "description": "Optional sampling temperature (e.g. 0.0 - 1.0).",
                },
                "max_tokens": {
                    "type": "integer",
                    "description": "Optional maximum number of output tokens.",
                },
            },
            "required": ["prompt"],
            "additionalProperties": False,
        },
    },
    {
        "name": "local_llm_embed",
        "description": (
            "Generate text embeddings using the local embeddings server (llama-server at EMBED_BASE_URL)."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "input": {
                    "oneOf": [
                        {"type": "string"},
                        {"type": "array", "items": {"type": "string"}},
                    ],
                    "description": "Text string or list of text strings to embed.",
                },
                "model": {
                    "type": "string",
                    "description": "Optional model name override.",
                },
                "summary_only": {
                    "type": "boolean",
                    "description": "If true, return only vector dimensions and the first 5 values instead of full vectors.",
                },
            },
            "required": ["input"],
            "additionalProperties": False,
        },
    },
]

TOOL_HANDLERS = {
    "local_llm_list_models": tool_list_models,
    "local_llm_chat": tool_chat,
    "local_llm_embed": tool_embed,
}


def send(msg: dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(msg, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def handle_request(req: dict[str, Any]) -> dict[str, Any] | None:
    method = req.get("method")
    req_id = req.get("id")
    params = req.get("params") or {}

    # Notifications have no id and require no response.
    if req_id is None:
        return None

    if method == "initialize":
        requested = params.get("protocolVersion")
        version = requested if requested in SUPPORTED_PROTOCOL_VERSIONS else SUPPORTED_PROTOCOL_VERSIONS[0]
        return {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": version,
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "local-llm-mcp", "version": "1.0.0"},
            },
        }

    if method == "ping":
        return {"jsonrpc": "2.0", "id": req_id, "result": {}}

    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS}}

    if method == "tools/call":
        name = params.get("name")
        args = params.get("arguments") or {}
        handler = TOOL_HANDLERS.get(name)
        if handler is None:
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32602, "message": f"Unknown tool: {name}"},
            }
        try:
            text = handler(args)
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "content": [{"type": "text", "text": text}],
                    "isError": False,
                },
            }
        except Exception as exc:  # noqa: BLE001
            log(f"Tool '{name}' failed: {exc}")
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "content": [{"type": "text", "text": f"Error: {exc}"}],
                    "isError": True,
                },
            }

    return {
        "jsonrpc": "2.0",
        "id": req_id,
        "error": {"code": -32601, "message": f"Method not found: {method}"},
    }


def main() -> None:
    log(f"Starting (LLM={LLM_BASE_URL}, EMBED={EMBED_BASE_URL})")
    for line in sys.stdin:
        raw = line.strip()
        if not raw:
            continue
        try:
            req = json.loads(raw)
        except json.JSONDecodeError as exc:
            log(f"Invalid JSON input: {exc}")
            send({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}})
            continue

        resp = handle_request(req)
        if resp is not None:
            send(resp)


if __name__ == "__main__":
    main()
