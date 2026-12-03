#!/usr/bin/env python3
"""Verify local MCP node, confirmation hints, host guardrails, and public Funnel edge."""

from __future__ import annotations

import argparse
import http.client
import ipaddress
import itertools
import json
import pathlib
import socket
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Dict, Tuple


def _load_env(env_path: pathlib.Path) -> Dict[str, str]:
    if not env_path.is_file():
        raise FileNotFoundError(f"Missing standalone.env: {env_path}")
    values: Dict[str, str] = {}
    for line in env_path.read_text(encoding="utf-8-sig").splitlines():
        if "=" in line and not line.lstrip().startswith("#"):
            k, v = line.split("=", 1)
            values[k.strip()] = v.strip()
    if not values.get("MESH_TOKEN"):
        raise ValueError("MESH_TOKEN is missing in standalone.env")
    return values


def _local_get(opener: urllib.request.OpenerDirector, url: str) -> Tuple[int, str]:
    try:
        with opener.open(url, timeout=5) as resp:
            return resp.status, resp.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read().decode("utf-8", errors="replace")


def _local_rpc(
    opener: urllib.request.OpenerDirector,
    url: str,
    token: str | None,
    ids: itertools.count,
    method: str,
    params: Dict[str, Any] | None = None,
) -> Tuple[int, Dict[str, Any]]:
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(
        url,
        data=json.dumps({
            "jsonrpc": "2.0",
            "id": next(ids),
            "method": method,
            "params": params or {},
        }).encode("utf-8"),
        headers=headers,
    )
    try:
        with opener.open(req, timeout=20) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")
        try:
            return exc.code, json.loads(body)
        except Exception:
            return exc.code, {"raw": body}


def _call_tool(
    opener: urllib.request.OpenerDirector,
    url: str,
    token: str,
    ids: itertools.count,
    name: str,
    arguments: Dict[str, Any],
) -> Tuple[bool, Dict[str, Any]]:
    code, payload = _local_rpc(opener, url, token, ids, "tools/call", {"name": name, "arguments": arguments})
    if code != 200 or "error" in payload:
        raise RuntimeError(f"RPC failure on {name}: HTTP {code} {payload}")
    res = payload["result"]
    text = "\n".join(item["text"] for item in res.get("content", []) if item.get("type") == "text")
    data = json.loads(text) if text else {}
    return bool(res.get("isError", False)), data


def _check_public_edge(public_base: str, token: str) -> Dict[str, Any]:
    host = urllib.parse.urlsplit(public_base).hostname
    if not host:
        raise ValueError(f"Invalid MESH_PUBLIC_URL: {public_base}")
    doh_url = "https://dns.google/resolve?" + urllib.parse.urlencode({"name": host, "type": "A"})
    with urllib.request.urlopen(doh_url, timeout=15) as resp:
        dns = json.load(resp)
    addrs = [
        item["data"] for item in dns.get("Answer", [])
        if item.get("type") == 1 and ipaddress.ip_address(item["data"]).is_global
    ]
    if not addrs:
        raise RuntimeError(f"Public DNS did not return a global IPv4 for {host}")
    addr = addrs[0]

    def _req(method: str, path: str, body_obj: Dict[str, Any] | None = None, auth: bool = False) -> Tuple[int, bytes]:
        conn = http.client.HTTPConnection(host, 443, timeout=15)
        conn.sock = ssl.create_default_context().wrap_socket(
            socket.create_connection((addr, 443), timeout=15),
            server_hostname=host,
        )
        headers = {"Host": host, "Content-Type": "application/json"}
        if auth:
            headers["Authorization"] = f"Bearer {token}"
        try:
            conn.request(method, path, body=json.dumps(body_obj) if body_obj else None, headers=headers)
            r = conn.getresponse()
            return r.status, r.read(512 * 1024)
        finally:
            conn.close()

    h_code, _ = _req("GET", "/health")
    u_code, _ = _req("POST", "/mcp", {"jsonrpc": "2.0", "id": 1, "method": "ping"})
    a_code, a_body = _req(
        "POST",
        "/mcp",
        {
            "jsonrpc": "2.0",
            "id": 2,
            "method": "initialize",
            "params": {
                "protocolVersion": "2025-06-18",
                "capabilities": {},
                "clientInfo": {"name": "gemini-mylocalpc-verify", "version": "1"},
            },
        },
        auth=True,
    )
    if h_code != 200 or u_code != 401 or a_code != 200:
        raise AssertionError(f"Public edge unexpected codes: health={h_code}, unauth={u_code}, auth={a_code}")
    parsed = json.loads(a_body.decode("utf-8"))
    if "result" not in parsed:
        raise AssertionError(f"Public initialize missing result: {parsed}")
    return {
        "public_base": public_base,
        "public_edge_ipv4": addr,
        "tls_verified": True,
        "health_status": h_code,
        "unauthenticated_status": u_code,
        "authenticated_initialize_status": a_code,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Verify Gemini-MyLocalPC deployment.")
    parser.add_argument("--port", type=int, default=8096)
    parser.add_argument("--skip-public", action="store_true")
    args = parser.parse_args()

    env_path = pathlib.Path.home() / ".config/remote-harness-mcp/standalone.env"
    values = _load_env(env_path)
    token = values["MESH_TOKEN"]

    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    ids = itertools.count(1)
    base_local = f"http://127.0.0.1:{args.port}"
    mcp_local = f"{base_local}/mcp"

    h_code, h_body = _local_get(opener, f"{base_local}/health")
    if h_code != 200:
        raise AssertionError(f"Local /health failed: {h_code} {h_body}")

    u_code, _ = _local_rpc(opener, mcp_local, None, ids, "ping")
    if u_code != 401:
        raise AssertionError(f"Unauthenticated /mcp expected 401, got {u_code}")

    i_code, init_payload = _local_rpc(
        opener,
        mcp_local,
        token,
        ids,
        "initialize",
        {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "verify", "version": "1"}},
    )
    if i_code != 200 or "result" not in init_payload:
        raise AssertionError(f"Local initialize failed: {i_code} {init_payload}")

    l_code, list_payload = _local_rpc(opener, mcp_local, token, ids, "tools/list")
    if l_code != 200 or "result" not in list_payload:
        raise AssertionError(f"tools/list failed: {l_code} {list_payload}")
    tools = {t["name"]: t for t in list_payload["result"]["tools"]}

    confirm_raw = values.get("MESH_CONFIRM_TOOLS", "")
    confirm_set = {x.strip() for x in confirm_raw.replace(";", ",").split(",") if x.strip()}
    for name in confirm_set:
        if name in tools and tools[name].get("annotations", {}).get("destructiveHint") is not True:
            raise AssertionError(f"Expected destructiveHint=True for {name}")
    for ro_name in ("read_file", "list_dir"):
        if ro_name in tools and ro_name not in confirm_set:
            if tools[ro_name].get("annotations", {}).get("destructiveHint") is not False:
                raise AssertionError(f"Expected destructiveHint=False for {ro_name}")

    _, status_res = _call_tool(opener, mcp_local, token, ids, "mesh_status", {})
    if "workspace" not in status_res:
        raise AssertionError(f"mesh_status unexpected response: {status_res}")

    _, tree_res = _call_tool(opener, mcp_local, token, ids, "desktop_input", {"action": "get_tree", "max_items": 3})
    if not tree_res.get("ok"):
        raise AssertionError(f"desktop_input get_tree failed: {tree_res}")

    guard_enabled = values.get("MESH_PROTECT_SENSITIVE_PATHS", "1").strip().lower() not in ("0", "false", "no", "off")
    guard_checked = False
    if guard_enabled:
        _, r_env = _call_tool(opener, mcp_local, token, ids, "read_file", {"path": str(env_path)})
        if "protected secret path" not in str(r_env.get("error", "")).lower():
            raise AssertionError(f"read_file on standalone.env was not blocked: {r_env}")
        _, w_win = _call_tool(opener, mcp_local, token, ids, "write_file", {"path": r"C:\Windows\rhm_guard_probe.txt", "content": "x"})
        if "protected path" not in str(w_win.get("error", "")).lower():
            raise AssertionError(f"write_file on C:\\Windows was not blocked: {w_win}")
        _, b_env = _call_tool(opener, mcp_local, token, ids, "bash_exec", {"command": "type standalone.env"})
        if "protected host guardrail" not in str(b_env.get("error", "")).lower():
            raise AssertionError(f"bash_exec referencing standalone.env was not blocked: {b_env}")
        guard_checked = True

    public_result = None
    if not args.skip_public and values.get("MESH_PUBLIC_URL", "").startswith("https://"):
        public_result = _check_public_edge(values["MESH_PUBLIC_URL"], token)

    print(json.dumps({
        "ok": True,
        "local_health": h_code,
        "local_unauthenticated_status": u_code,
        "server_name": init_payload["result"]["serverInfo"]["name"],
        "tool_count": len(tools),
        "confirm_tools_verified": sorted(confirm_set),
        "host_guardrails_verified": guard_checked,
        "get_tree_window": tree_res.get("window"),
        "public_edge": public_result,
        "credentials_printed": False,
    }, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False))
        sys.exit(1)
