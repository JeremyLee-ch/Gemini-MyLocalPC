# Gemini 规则模板与测试提示词

## 1. 粘贴到 Gemini 「Instructions for Gemini」（Saved Info）

打开 Gemini 网页端 **设置 → Instructions for Gemini**，添加以下内容（英文或中文均可，建议保留参数名）：

```text
When using the @MyLocalPC MCP connector on my Windows PC:
1. When starting a GUI application via run_script or bash_exec (PowerShell), always pass -WindowStyle Normal (for example: Start-Process notepad.exe -WindowStyle Normal) so the window opens visibly instead of inheriting a hidden background state.
2. Before sending type_text or keyboard shortcuts to a desktop app, always call desktop_input(action="get_tree", window="...") first and click the target input control to ensure focus, rather than blindly typing.
3. Prefer operating inside the configured default workspace unless I explicitly specify another directory.
```

> 说明：Saved Info **不能替代**新对话首条显式选中 `@MyLocalPC` 连接器芯片（Gemini 前端只有在你显式点选 `@MyLocalPC` 后才会把 MCP 工具注入会话），但能确保每次调用自动遵守启动窗口与聚焦规则。

---

## 2. 首次验收测试提示词（务必切到 Gemini **Task 模式**）

> ⚠️ 多步 MCP / 桌面 GUI 任务**必须切换为 Task 模式**；普通 Chat 模式单轮工具调用配额很低，容易中途报“工具调用配额用尽/未挂载”。

### 测试 A：文件与脚本链路

```text
@MyLocalPC 请检查这台电脑的连接状态（mesh_status），然后在默认工作目录运行 Python 计算 6 * 7，将结果写入 verify-test.json，并回读 verify-test.json 确认内容。
```

### 测试 B：Windows 桌面 GUI 端到端

```text
@MyLocalPC 请使用 Task 模式在我的电脑上完成：
1. 用 run_script 启动记事本（Start-Process notepad.exe -WindowStyle Normal），等待 1 秒；
2. 用 desktop_input(action="get_tree", window="记事本") 找到编辑区坐标并单击聚焦，输入 "HELLO_MYLOCALPC"；
3. 发送 Ctrl+S 打开另存为对话框，再用 get_tree 找到文件名输入框和保存按钮，将其保存到默认工作目录下的 gui-test.txt；
4. 用 read_file 回读 gui-test.txt 验证内容。
```
