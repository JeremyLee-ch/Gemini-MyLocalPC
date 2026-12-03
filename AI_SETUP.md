# AI_SETUP.md — Agent Runbook for One-Click Windows Deployment

This runbook is written for AI coding agents (Antigravity, Codex, Claude Code, Cursor) helping a user deploy **Gemini-MyLocalPC** on a Windows 10/11 PC so Gemini Web (Task mode) can safely operate their local files, scripts, and interactive desktop via `@MyLocalPC`.

## Strict Agent Rules (MUST FOLLOW)

1. **NEVER print or echo `MESH_TOKEN` or the contents of `connector-url.txt` into chat, logs, or summaries.** Tell the user the exact local file path so they copy it themselves.
2. **NEVER weaken NTFS ACLs** on `%LOCALAPPDATA%\RemoteHarnessMCP` or `%USERPROFILE%\.config\remote-harness-mcp\`.
3. **NEVER modify `MESH_CONFIRM_TOOLS` or `MESH_PROTECT_SENSITIVE_PATHS=0`** unless the user explicitly asks to disable them.
4. **Stop cleanly at Human Checkpoints** when interactive browser login (Tailscale / Funnel / Gemini Web) is required. Do NOT attempt to bypass authentication or CAPTCHAs.

---

## Phase 1: Preflight Check

Run a read-only PowerShell check to inspect prerequisites:

```powershell
Get-Command python -All -ErrorAction SilentlyContinue | Select-Object Source
Get-Command tailscale -ErrorAction SilentlyContinue | Select-Object Source
```

Check:
- OS is Windows 10/11 (`$PSVersionTable.PSVersion`).
- At least one **real** Python 3.10+ (`python.exe` + `pythonw.exe`) exists **outside** `\WindowsApps\`.
  - If missing, ask the user to install Python 3.12+ from `https://www.python.org/downloads/windows/` (checking "Add python.exe to PATH"), then wait for confirmation.
- `tailscale.exe` is installed.
  - If missing, ask the user to install Tailscale for Windows from `https://tailscale.com/download/windows`.

## Phase 2: Human Checkpoint 1 — Tailscale Sign-In

Check Tailscale status:

```powershell
tailscale status --json
```

If `BackendState` is not `"Running"` or `Self.DNSName` does not end in `.ts.net`:
- Ask the user to sign in to the Tailscale Windows app and enable MagicDNS / HTTPS certificates in the Tailscale admin console if needed. Wait for the user to confirm before continuing.

## Phase 3: Run One-Click Deployment

From the cloned repository root (`Gemini-MyLocalPC`), run:

```powershell
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\scripts\deploy.ps1
```

Optional overrides if the user requests custom directories:
- `-InstallDir "<custom_path>"` (default: `%LOCALAPPDATA%\RemoteHarnessMCP`)
- `-WorkspaceDir "<custom_path>"` (default: `%USERPROFILE%\RHM-Workspace`)
- `-ServerName "MyLocalPC"` (default: `MyLocalPC`)
- `-Port 8096` (default: `8096`)

**Handling `[ACTION_REQUIRED: TAILSCALE_FUNNEL]`**:
- If `deploy.ps1` exits with `[ACTION_REQUIRED: TAILSCALE_FUNNEL]` and prints a `https://login.tailscale.com/...` URL, present ONLY that URL to the user, ask them to open it in their browser to approve Tailscale Funnel on their tailnet, and re-run `deploy.ps1` once they confirm.

Verify `deploy.ps1` prints JSON with `"ok": true`, `"funnel_enabled": true`, `"health_status": 200`, and `"credentials_printed": false`.

## Phase 4: Automated Verification

Run:

```powershell
python .\scripts\verify.py
```

Confirm `"ok": true`, `"local_health": 200`, `"local_unauthenticated_status": 401`, `"confirm_tools_verified"` contains `["bash_exec", "run_job", "run_script"]`, `"host_guardrails_verified": true`, and `"public_edge"` shows `"health_status": 200`, `"unauthenticated_status": 401`, `"authenticated_initialize_status": 200`.

If `verify.py` fails, inspect the JSON error and fix before moving to Phase 5.

## Phase 5: Human Checkpoint 2 — Connect Gemini Web

Give the user these exact instructions (do NOT read `connector-url.txt` into chat):

1. Open `%USERPROFILE%\.config\remote-harness-mcp\connector-url.txt` in Notepad and copy the single URL line inside.
2. Open **Gemini Web** (`https://gemini.google.com`) → **Settings** → **Connections / Custom MCP** → Add connector:
   - **Name**: `MyLocalPC`
   - **URL**: paste the copied URL from `connector-url.txt`
   - **Auth**: None / URL token (already included in the URL)
3. *(Recommended)* Copy the snippet from `prompts/gemini-saved-info.md` into **Settings → Instructions for Gemini**.
4. Start a new Gemini chat, **switch mode to `Task`**, type `@MyLocalPC` and select the connector chip, then run Test A or Test B from `prompts/gemini-saved-info.md`.

## Troubleshooting Reference

| Symptom | Cause | Fix |
| :--- | :--- | :--- |
| Gemini says tools quota exhausted / not mounted mid-task | Used **Chat** mode instead of **Task** mode, or forgot `@MyLocalPC` chip on first turn | Switch to **Task** mode and explicitly select `@MyLocalPC` on turn 1 |
| `get_tree` slow or timed out | Scheduled task running at Below Normal priority (`Priority=7`) | Re-run `.\scripts\register_task.ps1` (enforces `<Priority>4</Priority>`) and `.\scripts\restart_node.ps1` |
| App launches hidden/minimized | Inherited background window state | Pass `-WindowStyle Normal` to `Start-Process` |
| Typing misses target box | Focus not set | Call `get_tree` -> `click` target control -> `type_text` |
| Want to pause public internet exposure | Funnel left on 24/7 | Run `.\scripts\toggle_funnel.ps1 -Action off` (and `-Action on` before next use) |
