# 独立计算与结果回传

## 先核对任务

在个人 Windows 账户的 PowerShell 7.3 及以上版本中操作。成员申请、配对和线路绑定见[接入说明](enrollment.md)和[线路说明](routes.md)。用户没有明确要求运行时，只做只读检查。

```powershell
$base = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$dir = Join-Path $base 'skills\lab-old\scripts'
$run = Join-Path $dir 'Invoke-LabCase.ps1'
$check = Join-Path $dir 'Test-LabOld.ps1'
& $run -Action List
& $check -Mode Tools -NoOpen
```

`List` 读取本机历史记录，不能证明远端正在运行。`Tools` 只读检查可见进程数量、逻辑处理器数、可用空间和已安装软件版本。使用获准的计算时段和核数，确认版本匹配、软件许可和剩余存储。进程数为零不能证明许可或资源完全空闲。不要为了空出核数关闭别人打开的软件。

## 提交一项新计算

1. 创建干净的输入目录，放入本次所需入口和依赖。`Source` 整个目录都会上传。拒绝链接、旧结果、密钥和无关内容，检查 journal、MATLAB 脚本和 UDF。所有相对路径从服务器独立的 `work` 目录开始。不要依赖本机盘符、提交端网络共享或本机许可证。先验证能无交互退出。
2. 按实际情况选一个示例。`Version` 必须与 `Tools` 返回的 `version` 完全一致。`Cores` 是获准的 Fluent 核数，范围 1 到 48 且不得超过服务器逻辑处理器数。MATLAB 使用单计算线程。示例只做本地校验，无权启动新算例。
3. `Files` 在提交前指定本次要取回的报告相对路径。不要列出原始 case、data、网格或 MAT 文件。先用 `Validate` 做离线检查，不能将其当成软件许可、UDF 编译、收敛性或内存验证。

```powershell
# Fluent 示例，使用自己的目录、版本和核数
$plan = @{
  Engine='Fluent'; Source='D:\Example\Fluent\input'; Entry='run.jou'
  Version='22.1.0'; Model='3ddp'; Cores=2
  Files=@('reports/temperature.csv','residual.txt')
}
& $run -Action Validate @plan
```

```powershell
# MATLAB 示例。脚本名使用字母开头，保存在输入目录顶层
$plan = @{
  Engine='MATLAB'; Source='D:\Example\MATLAB\input'; Entry='compute.m'
  Version='23.2.0'; Files=@('summary.csv')
}
& $run -Action Validate @plan
```

确认了输入、核数和时段并获准后只提交一次。`-NoOpen` 允许复用已经打开的隧道，且不会为了自动切换而打开窗口。已绑定按需自动打开并允许提示时，可以移除此开关。

```powershell
$reply = & $run -Action Submit @plan -NoOpen | ConvertFrom-Json
$reply | Select-Object job,transport,handoff,canDisconnect,finished,local
$id = $reply.job
```

如果只需要验证环境，且用户明确要求测试并有空闲时段，可单独运行 `& $run -Action Probe -NoOpen`。它也会创建真实服务器任务，执行约 30 秒的固定算术计算，无需 Fluent 或 MATLAB 许可证。用同一任务号查 `Status` 和 `Fetch`，得到的 `summary.csv` 应含 `300000,45000150000`。默认的连接检查不会执行此操作。

## 什么时候可以关机

| 服务器回读 | 如何处理 |
| --- | --- |
| `handoff=ServerRunning` 且 `canDisconnect=true` | 新 SSH 命令已核对服务器回执、原提交进程已退出、独立工作进程和求解器启动进程仍存活。服务器依赖均独立时，允许提交端断网、休眠或关机。 |
| `PendingVerification`、未收到回复或只看到任务号 | 暂不确认能关机。查原任务状态。大文件可能仍在解压，不要重复提交。 |
| `Completed` | 已结束运行且完成预定导出。检查日志、程序退出码、预期文件和数值结果。 |
| `NeedsReview`、`SetupError`、`SolverError` 或 `ReviewOutputs` | 核对服务器状态、日志和缺失输出。未核实前不重新运行。 |
| `SERVER_BUSY` | 可见其他求解器或有另一个独立任务占用。此次不会排队或停止任何进程。 |
| `INDEPENDENT_EXECUTION_NOT_PERMITTED` 或 `NOT_INDEPENDENT` | 主机不满足独立运行条件。请管理员核实允许的计算方式，不更改主机策略。 |

本机凭据失效后可能无法查询或取回文件。提前核对计算时段和授权期限。服务器停电、重启、操作系统回收进程、许可证用尽或程序异常退出均可能中断计算。请在算例中设置可恢复的检查点。客户端关机期间不会同步、监视或自动下载结果。

## 重新连接

重新定义上文变量并从 `List` 找回本人的任务号。只有一个对话负责提交。其他对话用同一任务号查看，避免重复提交。

```powershell
& $run -Action List
# 将 $id 设为 List 给出的实际任务号
& $run -Action Status -Job $id -NoOpen
& $run -Action Logs   -Job $id -NoOpen
& $run -Action Fetch  -Job $id -NoOpen
```

- `Status` 核对登记、匹配的回执和进程创建时刻。`Logs` 仅取预先截取的日志尾部，每份最多 128 KiB。`Fetch` 只取已结束任务的导出，按 SHA-256 和长度重新打开核对。同名文件内容变化时保留旧件。`skipped` 为跳过的文件及原因。日志可能含警告或敏感数据，按本人资料处理。
- 每个任务上限 32 项小结果，单项 5 MiB，含日志合计 20 MiB。可用格式为 CSV、TSV、TXT、JSON、OUT、LOG、TRN、RPT、PNG、JPG、JPEG 和 SET。大型文件留在服务器 `%USERPROFILE%\cases\<任务号>\work`。成员本机在 `%USERPROFILE%\LabOld\计算任务\<任务号>`，进度快照在 `progress`，结果在 `results`。保留任务登记文件。
- 旧 `lc-` 任务用 `Status -Job $id -Tail 8` 和 `Fetch -Job $id -Files ...`。只查状态或取既有小文件，不会把原任务迁移到独立模式。保持旧作业原有登录与会话，直至确认结束。

## 实现与限制

每次新任务只编译随包的 [单任务程序源码](../scripts/LabDetachedWorker.cs)，用本机系统 .NET Framework 4.8 的 64 位 C# 编译器，按次上传并校验哈希。程序仅以成员普通权限运行，检查 Windows SSH 父作业是否明确允许创建独立进程，并复验身份、工作目录、安装版本和空闲状态。没有服务、计划任务、桌面接管或常驻远程命令监听。服务器还要允许该成员运行已审核的自编未签名程序。系统不允许时停止，勿降低安全策略。参见微软的[作业对象](https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects)和[进程创建标志](https://learn.microsoft.com/en-us/windows/win32/procthread/process-creation-flags)。
