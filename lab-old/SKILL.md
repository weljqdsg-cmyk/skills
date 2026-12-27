---
name: lab-old
description: "使用 Windows 工作站上已有的 EasyTier 和 OpenSSH 别名 lab-old 连接旧服务器。适用于用户指定旧服务器或 lab-old 的连接校验、远程算例传输、Fluent 或 MATLAB 计算、日志与进度查询。普通本地计算和其他主机不使用此连接。"
---

# 旧服务器 SSH

复用当前 Windows 用户的 SSH 登录和已校验的本机启动器。不同 Work 共用同一个连接入口。只操作本次用户指定的项目，不沿用其他对话中的算例名、目录或执行授权。

## 先做只读检查

在本机 PowerShell 7 使用技能目录下的 [Test-LabOld.ps1](scripts/Test-LabOld.ps1)。默认用户级安装可以从任意目录调用。

```powershell
$skillRoot = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
& (Join-Path $skillRoot 'skills\lab-old\scripts\Test-LabOld.ps1') -Mode Check
```

| 用户意图 | 模式 | 结果 |
| --- | --- | --- |
| 只输入 `$lab-old` 或检查登录 | `Check` | 远端主机、账户、算例目录、可用空间与连接方式 |
| 看计算状态 | `Status` | 可见的 Fluent、MATLAB 候选进程数和前 32 项进程信息 |
| 查软件版本 | `Tools` | 在 PATH、安装环境变量、注册表和常规安装目录中找到的程序与版本 |

三种模式均先核对本机身份、启动器哈希、SSH 身份和远端算例目录。启动器可以启动或复用本机网络客户端。服务器上的检查均为只读，不启动求解器。只选择所需模式即可。

只有返回 JSON 中的 `ssh` 为 `OK` 且命令成功时才继续。工作环境隔离了本机用户或网络时，按正常权限流程在原账户下执行同一检查。若主机、账户、密钥或启动器不匹配，停止操作并指出失败项。保留固定的主机密钥、严格校验和普通用户权限。不要向对话或仓库输出凭据、私钥或组网配置。

## 执行指定任务

- 使用返回的 `cases` 作为默认算例根目录。SFTP 登录后的对应相对目录为 `cases/`。按用户指定的子目录操作，定位不清时先只读查找，重名时确认目标。
- 使用本机 Windows OpenSSH 的 `ssh.exe -T -n lab-old` 执行非交互命令。远端为 Windows，PowerShell 命令需显式调用 `powershell.exe -NoProfile -NonInteractive -Command`。文件名和日志只作为数据，不作为代码执行。
- 文件传输使用 `scp.exe -B` 或 `sftp.exe -b - lab-old`。先核实用户指定的文件、存放位置、同名文件和剩余空间，传后核对大小或 SHA-256。避免默认上传整个工作区、覆盖或删除其他文件。大文件注意中继限速。
- 查询进度时核对目标算例的最新日志时间、步数、残差和输出文件。仅凭进程名无法判断哪个算例正在运行或是否收敛。
- 明确要求启动计算时，再检查所选版本、许可证、输入、目录及资源。避免重复提交。长任务先验证断开 SSH 后的运行方式和日志位置。区分程序可见、任务已启动、有计算进展和已完成。

## 本机依赖

这份技能使用已有的 `lab-old` OpenSSH 别名、普通用户、远端用户目录下的 `cases` 文件夹，以及已审核的 `Start-LabOld.cmd` 和 `Start-LabOld.ps1`。启动器的 `check` 模式应校验专用主机公钥、严格 SSH 配置和组网节点，成功时返回退出码 0、`SSH OK   主机名\用户名` 及 `Route: p2p` 或 `Route: relay(2)`。不要用仅输出成功标记的脚本代替真实检查。

本机配置单独保存在 `%USERPROFILE%\.ssh\lab-old-skill.json`。若缺少此文件，先确认工作站、目标主机、普通账户及可信启动器。下面仅列出字段格式，示例值不可直接用于连接。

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
