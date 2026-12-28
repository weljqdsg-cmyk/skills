---
name: lab-old
description: "用户要求使用旧服务器或 lab-old 传文件、后台跑 Fluent 或 MATLAB、查计算进度或取结果时，用本机已有 EasyTier 和 OpenSSH 连接，不需要打开远程桌面。适用于这台工作站上的不同 Work。普通本地任务和其他主机不使用这条连接。"
---

# 旧服务器后台计算

在本机原 Windows 账户下用 PowerShell 7 连接已配对的旧服务器普通账户。优先让用户用自然语言交代任务，由你运行命令、核对日志和取回文件。常规后台工作无需 RustDesk、ToDesk、管理员或用户手输命令。当前请求决定范围。不同 Work 可以查同一任务号，不自动沿用其他项目中的算例或授权。

## 按目的选择入口

从任意目录调用 [连接检查](scripts/Test-LabOld.ps1) 和 [后台任务](scripts/Invoke-LabCase.ps1)。在每个新的 PowerShell 会话先定义两个路径。

```powershell
$codexRoot = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$dir = Join-Path $codexRoot 'skills\lab-old\scripts'
$check = Join-Path $dir 'Test-LabOld.ps1'
$run = Join-Path $dir 'Invoke-LabCase.ps1'
```

- 单说 `$lab-old` 或问能否连接时，执行 `& $check -Mode Check`。查候选进程用 `-Mode Status`，核对已装程序的完整路径和版本用 `-Mode Tools`。这些检查在远端只读。
- 问已有任务时先执行 `& $run -Action List` 查本机最近 40 条提交记录。用任务号、项目来源和入口文件定位目标。确认目标后执行 `& $run -Action Status -Job $id -Tail 8`。多项目重名又无法区分时才询问。只读查询不提交计算。
- 仅传文件时，先核实两端位置和同名项，检查空间，使用本机 Windows OpenSSH 的 `scp.exe -B` 或 `sftp.exe -b - lab-old`，传后校验大小和 SHA-256。远端默认工作根为 `%USERPROFILE%\cases`，在 SFTP 下对应 `cases/`。不要默认覆盖、删除、同步项目。外部网络下载位置按当前 Work 约定确认。
- 只有用户明确交代运行，才按下面的提交步骤启动求解。长任务提交前说明本机需开机、联网、保持登录且不休眠。用户可以最小化或关闭远程桌面。实测本机后台进程能保持 SSH 会话，在提交命令返回后继续工作。会话断开可能终止远端程序，不能承诺断网、注销或重启后继续。

## 提交一次明确的计算

1. 查看 `Tools` 返回的产品版本、`Status` 的现有进程和算例所需许可证、核心数及两端容量。按任务选版本，禁止把演示版本、核数或其他 Work 的选择当作默认配置。若用户没指定且有多种可用版本，优先检查算例版本，仍不明确再问。保留现有桌面任务和授权配置。
2. 只把用户指定的入口和依赖复制到独立输入目录。检查脚本、journal、数据和 UDF 的实际内容与相对路径，避免交互提示、绝对路径写出、旧结果、凭据、链接与项目无关文件。`Source` 整个目录会传到服务器，不要直接使用整个 Work。设好检查点和预期输出，预留求解和结果所需空间。大文件可能受中继限速。
3. 下方各分支仅供选用。把路径、版本、入口、模型、核心数和需要返回的相对文件名改成实际参数。`Version` 使用 `Tools` 返回的完整版本号。先用 `Validate` 做离线检查。核对内容后执行一次 `Submit`，记录返回的 `job`。提交中断时先查登记和远端状态，避免重复运行。

```powershell
# Fluent 示例。顶层文件 run.jou 要能自行写结果并退出。
$spec = @{
    Engine='Fluent'
    Source='D:\Example\one-case'
    Version='22.1.0'
    Entry='run.jou'
    Model='3ddp'
    Cores=1
    Files=@('run.trn','out/solution.dat.h5')
}
```

```powershell
# MATLAB 示例。只选一种引擎。独立入口使用不含参数的 MATLAB 标识符。
$spec = @{
    Engine='MATLAB'
    Source='D:\Example\one-matlab-job'
    Entry='run_case.m'
    Files=@('out/answer.csv')
}
```

```powershell
& $run -Action Validate @spec
# 仅在核对通过并获用户运行授权后执行下一行。
$receipt = & $run -Action Submit @spec | ConvertFrom-Json
$id = $receipt.job
& $run -Action Status -Job $id -Tail 8
```

Fluent 使用 `-g -wait -tN -i` 和明确的模型维度与精度，必要时结合 `fluent-background-udf` 检查批处理、并行环境和 UDF。让 journal 在末尾正常退出。MATLAB 使用 `-wait -batch -noFigureWindows -singleCompThread`。独立测试入口曾在结果写完后未退出。确有需要时，在单独准备的入口中完成输出关闭、断言和成功标记后再显式退出。不要无条件返回 0、吞掉错误或改写原件。

## 跟踪和取回

- 登记在 `<本机启动器目录>\计算任务\<任务号>`，远端在 `%USERPROFILE%\cases\<任务号>\work`。每次新建独立目录。`job.json` 记录输入，`receipt.json` 记录本机进程，`local.json` 记录阶段与回传哈希。文件回到本机任务目录的 `results` 子目录。校验后再交付。不要调用内部 `Worker` 或手改登记文件。
- `Staged` 只说明已提交。`InSession` 说明已准备启动。核对 `remote.run`、`remote.launcherLive`、日志时间、残差、迭代步或本次输出判断实际进度。`workerAlive` 和 `managerLive` 只表示会话进程状态。`remote.changes` 包含最新的顶层文件，也可能含输入。
- 后台进程在程序退出后按 `Files` 自动取回文件，同时收集标准输出、错误日志和 MATLAB 日志。只用工作目录内的正斜杠相对路径，不要通配符。输出名称不能与输入重名。对照 `remote.exit.code`、`local.processExit`、`local.received` 和 `local.missing`，检查 `reviewStderr` 及所有非空错误日志。`Exited` 表示进程正常退出且所列文件已取回。计算是否成功仍需看本次结果、结束标记、收敛和物理量。
- `SolverError`、`CollectionIncomplete`、`Check…`、远端不可达或本机进程消失时，保留现场。通过 `Status`、`worker.err` 和远端文件查明停在哪一步。连接恢复后仅补取已稳定的指定文件，例如 `& $run -Action Fetch -Job $id -Files 'out/answer.csv'`。`last-fetch.json` 记录最近一次补取，原退出状态保留。同名内容不同时保留两个版本。没有退出证据就报告状态未核实，不自动重投、不按进程名批量结束任务。
- 给用户说明任务号、实际版本与核数、当前证据、结果位置和待核实项。只交付本次需要的内容。日志可能含机器名、授权地址或路径，避免在公开内容中暴露。

## 连接边界

检查脚本调用本机启动器的 `Start-LabOld.cmd check` 并校验原启动器、路由、主机和账户。若环境隔离了用户配置或网络，用执行工具的正常权限流程在本机原账户运行。校验失败时暂停远端操作并报告错误，核对下方的[本机依赖](#本机依赖)。不要复制私钥、输出组网密钥、更换主机指纹、关闭校验或切换管理员。

额外的只读查询可在身份核实后使用 `ssh.exe -T -n -o BatchMode=yes -o StrictHostKeyChecking=yes lab-old`。远端 PowerShell 使用 `powershell.exe -NoProfile -NonInteractive -Command`，按字面路径处理数据，禁止把日志或任意文件名拼成命令。交互桌面和管理员操作不属于普通 SSH 计算任务。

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

`Test-LabOld.ps1 -Mode Local` 仅检查本机身份、配置和两份启动器的摘要，返回配对信息和任务根目录，不启动网络连接。`List` 和 `Validate` 使用这个模式。`Submit`、`Status` 和 `Fetch` 额外核对 SSH 目标。更新时同步复制两个脚本。`Invoke-LabCase.ps1` 核对检查脚本的 SHA-256，统一按 UTF-8 和 LF 计算，兼容 Git 的 CRLF 检出。
