"""
restore_claude_mcp.py — Ensures Claude Desktop always has the thunderbird-email MCP server configured.
Run at Windows login via the Startup folder (restore_claude_mcp.vbs).
Safe to run multiple times; only patches if the entry is missing.
"""
import json
import os
from pathlib import Path


CONFIG_PATH = Path(os.environ["APPDATA"]) / "Claude" / "claude_desktop_config.json"

MCP_ENTRY = {
    "command": "node",
    "args": [str(Path(os.environ.get("ProgramData", "C:\\ProgramData")) / "claude-custom-tools" / "claude-mail" / "mcp-server" / "server.js")]
}

config = {}
if CONFIG_PATH.exists():
    try:
        config = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
    except Exception:
        pass

if config.get("mcpServers", {}).get("thunderbird-email") == MCP_ENTRY:
    # Already correct — nothing to do
    raise SystemExit(0)

config.setdefault("mcpServers", {})["thunderbird-email"] = MCP_ENTRY

CONFIG_PATH.parent.mkdir(parents=True, exist_ok=True)
CONFIG_PATH.write_text(json.dumps(config, indent=2, ensure_ascii=False), encoding="utf-8")
