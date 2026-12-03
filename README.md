# Gemini-MyLocalPC

让 **Gemini 网页端（Task 模式）** 像本地助手一样，安全地操作你的 Windows 电脑——读写指定工作区文件、运行 Python/PowerShell 脚本、抓取窗口控件树并执行桌面键鼠自动化。

> 基于开源项目 [LevRa7/remote-harness-mcp](https://github.com/LevRa7/remote-harness-mcp) (`v0.7.6`, MIT) 深度适配 Windows 桌面场景，包含调度修复、UIA 弹窗/DPI/子进程防卡死修复，以及“命令脚本弹窗确认 + 本机禁区拦截”双层安全护栏。

```text
Gemini 云端 Task 模式 (@MyLocalPC)
   └─► HTTPS (Tailscale Funnel)
         └─► 本机 127.0.0.1:8096 (RemoteHarnessMCPNode, 用户桌面会话 Normal 优先级)
               ├─► 权限门禁：bash_exec / run_script / run_job 需你在 Gemini 点“允许”
               ├─► 本机禁区：拦截密钥文件 / .ssh / C:\Windows / 高危破坏命令
               └─► 文件读写 · 脚本执行 · Windows UIA 桌面自动化
```

---

## 最快上手：发给你的 AI 助手一键配置

如果你正在使用 **Antigravity / Codex / Claude Code / Cursor** 等 AI 编程助手，不需要自己敲命令——直接把本仓库地址和下面这段话发给它即可：

```text
请读取 https://github.com/JeremyLee-ch/Gemini-MyLocalPC 里的 AI_SETUP.md，按里面的步骤帮我在当前 Windows 电脑上一键部署和配置 Gemini-MyLocalPC，并完成 verify.py 验收。注意绝对不要把密钥或 connector-url.txt 内容打印到聊天里；需要我登录 Tailscale、开启 Funnel 或往 Gemini 粘贴连接地址时再提醒我操作。
```

---

## 手动部署（3 条命令）

**前置条件**：Windows 10/11、Python 3.10+（从 python.org 安装的真实 `python.exe`，非 Microsoft Store 别名）、[Tailscale for Windows](https://tailscale.com/download/windows)（已登录在线）。

```powershell
git clone https://github.com/JeremyLee-ch/Gemini-MyLocalPC.git
cd Gemini-MyLocalPC
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\deploy.ps1
```

部署完成后运行一键校验：

```powershell
python .\scripts\verify.py
```

然后打开 `%USERPROFILE%\.config\remote-harness-mcp\connector-url.txt` 复制里面的连接地址，添加到 Gemini 网页端的自定义 MCP 连接器（命名为 `MyLocalPC`）即可。

> **为什么没有把上游源码直接堆进仓库？**
> `scripts/deploy.ps1` 会自动拉取上游固定基线（`LevRa7/remote-harness-mcp@60eda80`, v0.7.6）并在本地应用 `patches/` 下的全部补丁，保证来源透明、仓库轻量且 100% 可复现。

---

## 相比上游 `v0.7.6` 解决了哪些关键问题？

1. **Windows 桌面 GUI 与脚本稳定性**（`patches/gui-and-runscript-fix.patch`）
   - `get_tree` 跳过最小化同名窗口、追踪 `GetLastActivePopup` / `#32770`“另存为”模态弹窗、移除运行时 `csc.exe` 编译开销；
   - 补齐 64 位 Win32 `HWND` 签名、高 DPI 物理像素坐标自动换算、模态弹窗命中后隔离后台窗口控件；
   - `run_script` / `bash_exec` 使用 `TemporaryFile` + 超时整树终止 + 读取字节上限（防止子进程继承管道卡死或海量输出 OOM），并将 `pythonw.exe` 服务下的脚本自动切回控制台 `python.exe`、PowerShell 加上 `-NonInteractive`。
2. **独立模式定时调度修复**（`patches/scheduler-fix.patch`）
   - 修复 standalone 模式下未启动后台 `mesh-scheduler` 轮询的问题；增加文件读写线程锁（`RLock`/`Lock`）与单条异常隔离。
3. **默认安全双护栏**（`patches/security-hardening.patch` + `scripts/deploy.ps1`）
   - **默认给命令/脚本加确认弹窗**：`MESH_CONFIRM_TOOLS=bash_exec,run_script,run_job` 会将这 3 个工具标记为 `destructiveHint: true`，Gemini 调用前会先弹窗给你看参数、点允许才执行；只读和常规 `desktop_input` 不烦人。
   - **本机禁区硬拦截**：`MESH_PROTECT_SENSITIVE_PATHS=1` 直接在服务端阻止读写/分享 `standalone.env`、`connector.json`、`.ssh`、`.gnupg`、`.aws/credentials`，阻止写入 `C:\Windows`、`Program Files`、`ProgramData`、启动项及服务端自身代码目录，并拦截 `format`/`diskpart`/`bcdedit`/系统盘递归删除等危险指令。
   - **权限收敛**：自动锁定安装目录与凭据文件 NTFS ACL，安装后立即删除包含明文 token 的临时安装日志，并强制计划任务以 `Priority=4`（Normal）运行，避免任务调度器默认 `Priority=7` 拖慢 UIA 识别。

---

## 日常使用必读（避坑指南）

1. **必须使用 Gemini 的 `Task` 模式**：普通 `Chat` 模式对单轮工具调用有严格配额限制，多步文件/桌面任务会中途报错；切到 **Task 模式**即可稳定完成多步协作。
2. **新对话第一条必须显式点选 `@MyLocalPC`**：Gemini 前端仅在消息里选中 `@MyLocalPC` 连接器芯片时才会把 MCP 工具注入会话；可在 Gemini 设置里粘贴 [prompts/gemini-saved-info.md](prompts/gemini-saved-info.md) 的规则，自动约束 `-WindowStyle Normal` 和 `get_tree` 先聚焦习惯。
3. **不用时可随时一键关闭公网入口**：
   ```powershell
   .\scripts\toggle_funnel.ps1 -Action off   # 关闭公网入口
   .\scripts\toggle_funnel.ps1 -Action on    # 重新开启
   .\scripts\toggle_funnel.ps1 -Action status
   ```
4. **Windows 权限提醒**：如果当前以 Windows 内置 `Administrator` 账号登录且未启用 `FilterAdministratorToken`，计划任务即使设为 `Limited` 也会继承管理员高权限令牌；请务必保持 `MESH_CONFIRM_TOOLS` 和 `MESH_PROTECT_SENSITIVE_PATHS=1` 开启，或改用标准用户账号。

---

## 仓库结构

```text
Gemini-MyLocalPC/
├── README.md                      # 项目说明与 AI 一键配置提示词
├── AI_SETUP.md                    # 给 AI 助手执行的确定性部署手册
├── LICENSE                        # MIT 协议与上游版权声明
├── patches/
│   ├── UPSTREAM_PIN.json          # 锁定的上游 v0.7.6 commit 与补丁清单
│   ├── scheduler-fix.patch        # 独立调度器 + 线程锁修复
│   ├── gui-and-runscript-fix.patch# Windows GUI / DPI / 子进程超时与输出上限修复
│   └── security-hardening.patch   # 确认弹窗动态标记 + 本机禁区护栏
├── scripts/
│   ├── deploy.ps1                 # 一键部署主脚本（可自定义安装/工作区路径）
│   ├── apply_patches.py           # 纯标准库补丁应用器（无需安装 git）
│   ├── register_task.ps1          # 注册 Normal 优先级用户登录自启任务
│   ├── restart_node.ps1           # 重启节点并等待 /health 200
│   ├── toggle_funnel.ps1          # 开关 Tailscale Funnel
│   └── verify.py                  # 本机 + 护栏 + 公网 TLS 端到端自检
└── prompts/
    └── gemini-saved-info.md       # Gemini Saved Info 规则与 Task 测试模板
```

---

## 致谢与协议

- 上游核心引擎：[LevRa7/remote-harness-mcp](https://github.com/LevRa7/remote-harness-mcp)（MIT License）
- 本仓库代码与脚本同样基于 [MIT License](LICENSE) 开源。
