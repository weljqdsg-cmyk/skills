---
name: lab-old
description: "当用户提到旧服务器或 lab-old，要求首次部署、申请接入、导入邀请、连接、传文件、运行 Fluent 或 MATLAB、查进度、取结果或查看和操作远程桌面时使用。按意图选用 SSH 或 RustDeskMCP，也可在同一任务中配合使用。限本人申请或已授权的实验室旧服务器。"
---

# 旧服务器

用户只需说目标，无需选择协议或再调用其他技能。先按任务选择能完成工作的方式。使用本人的 Windows 登录账户。原配对要求 PowerShell 7.2 以上，成员接入要求 7.3 以上。脚本位于本技能的 `scripts` 目录。

```powershell
$codexRoot = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$tools = Join-Path $codexRoot 'skills\lab-old\scripts'
$check = Join-Path $tools 'Test-LabOld.ps1'
$run = Join-Path $tools 'Invoke-LabCase.ps1'
$d = Join-Path $tools 'Invoke-LabDesktop.ps1'
```

## 首次部署先做这一步

用户希望安装并部署或申请接入，或交来 .labold 文件时，按[新成员接入流程](references/enrollment.md)操作。先执行 `& (Join-Path $tools 'Join-LabOld.ps1') -Action Status`。没有配对且用户要求部署时，执行 `-Action Prepare` 并只给出申请文件和摘要，随后等待批准。不要要求新成员先提供启动器、组网密钥或服务器地址。若历史配对已存在，保留原配置，不重复申请。单纯查连接只做检查。

| 用户的目标 | 如何执行 |
| --- | --- |
| 只说“旧服务器”“能连上吗”或只调用 `$lab-old` | 先运行 `& $check -Mode Check`，报告实际连接结果。不要主动打开桌面。 |
| 传文件、后台运行 Fluent 或 MATLAB、查计算进度、取结果 | 按[后台计算与文件传输](references/background.md)走 SSH。无需启动桌面。查询已提交任务先用 `& $run -Action List` 结合任务号和当前项目定位。 |
| “桌面能用吗”或检查两种连接 | 执行 `& $d -Action Check`。分别说明 SSH 和 MCP 状态。此操作不会取图或发送键鼠。桌面依赖缺失时仍可单独核对 SSH。 |
| 看窗口、看屏幕上的曲线、操作图形界面 | 按[桌面操作](references/desktop.md)核对目标后使用 RustDeskMCP。先获取画面，按用户要求只看或操作。 |
| 同时查看窗口和取文件 | 结合两种方式，核对同一个算例的目录、版本和任务号。桌面用户和 SSH 计算账户可能不同。只报告各自实际核实的结果。 |

只查进度时优先读已有任务和日志。如果用户指定查看窗口，必须核实远端画面。桌面暂不可用时，先完成能通过 SSH 完成的部分，并说明尚未看到的内容。只要求查看时不要发送输入、提交计算或重跑。

身份或主机校验失败就停止相应远程操作，不替换主机指纹、不切换管理员。只处理本次交代的任务。不得索取、保存或转发密码、验证码和私钥。认证及管理员确认由用户本人在应用中完成。不同 Work 可以按任务号查同一计算，不得复用另一个对话的桌面会话标识或输入票据。

## 本机依赖

以下字段只供维护原有的手动配对。新成员由接入脚本管理独立的 SSH 配置、EasyTier 客户端和启动流程，不需要手工填写。原有工作站使用已有的 `lab-old` OpenSSH 别名、普通用户、远端用户目录下的 `cases` 文件夹，以及已审核的 `Start-LabOld.cmd` 和 `Start-LabOld.ps1`。启动器的 `check` 模式应校验专用主机公钥、严格 SSH 配置和组网节点，成功时返回退出码 0、`SSH OK   主机名\用户名` 及 `Route: p2p` 或 `Route: relay(2)`。不要用仅输出成功标记的脚本代替真实检查。

本机配置单独保存在 `%USERPROFILE%\.ssh\lab-old-skill.json`。缺少此文件时，申请接入请直接使用 `Join-LabOld.ps1 -Action Prepare`。下方字段仅用于排查旧版手工配对的历史配置，不能用于新成员接入。

```json
{
  "workstation": "LOCAL-PC",
  "localUser": "local-user",
  "server": "REMOTE-PC",
  "remoteUser": "remote-user",
  "launcherDirectory": "D:\\Example\\Launcher",
  "cmdSha256": "经过审核的 CMD 文件的 SHA-256",
  "scriptSha256": "经过审核的 PowerShell 文件的 SHA-256"
}
```

通过独立可信渠道确认启动器和目标身份后，可用 `Get-FileHash -Algorithm SHA256 -LiteralPath 文件路径` 核对两项摘要。配置文件放在技能目录和 Git 仓库之外。新电脑还需要单独完成网络和 SSH 配对。

`Test-LabOld.ps1 -Mode Local` 仅检查本机身份、配置和两份启动器的摘要，返回配对信息和任务根目录，不启动网络连接。`List` 和 `Validate` 使用这个模式。`Submit`、`Status` 和 `Fetch` 额外核对 SSH 目标。升级时保留整套脚本。桌面功能另需执行一次[本机绑定](references/desktop.md#首次绑定)，不影响仅使用 SSH 的工作站。`Invoke-LabCase.ps1` 核对检查脚本的 SHA-256，统一按 UTF-8 和 LF 计算，兼容 Git 的 CRLF 检出。
