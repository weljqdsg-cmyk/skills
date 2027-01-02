# 双线路和校验

## 首次准备

沿用[技能入口](../SKILL.md)中的 `$tools`、`$check`、`$pair` 和 `$run`。前提是已导入本人的有效成员回执。仅有 GitHub 文件或服务器设备号无法登录。

1. 运行 `& $pair -Action Status`。该操作只读本地绑定。新成员主线端口为 `22023`，管理接口 `31187`，备用端口 `22024`。早期手动配对对应主线 `22022`、备用 `22023`。请使用本机返回的端口。
2. 取得单独的端口转发许可后，由本人使用官方 Windows RustDesk，在目标服务器的 TCP 隧道页面保存一条专用转发。本机只监听 `127.0.0.1` 上的备用端口，目标填远端 `127.0.0.1`、端口 `22`。请核对设备身份，在 RustDesk 内完成认证，保留端口列表。按最小权限仅开获准使用的功能。不可发放共用桌面密码。
3. Windows 助手点“绑定备用线路”。或在本人本机命令行选择下方一种方式。绑定会校验官方程序签名和摘要、监听进程、固定主机公钥、普通账号、SSH 和 SFTP 个人目录。客户端不负责替他人登录。

```powershell
# 已打开且已验证身份的隧道，后续只复用
& $pair -Action Bind
# 或者选择按需自动打开。仅由本人在本机提示中填写公共服务设备号，勿填写密码
& $pair -Action Bind -AutoOpen
# 查看本机状态
& $pair -Action Status
```

每位成员应在本人工作站上独立绑定。只复用模式不保存设备号。自动打开模式用 Windows 当前用户数据保护保存该设备号，不存密码。只支持已保存的官方 RustDesk 公共服务转发，同一工作站 90 秒内最多尝试打开一次。设备号必须由本人通过可信途径核对。自建服务或不希望打开窗口时，用已开隧道和 `-NoOpen`。客户端未运行或认证失效时可能需本人登录。RustDesk 程序更新后重新验证绑定。`& $pair -Action Disable` 可归档并停用本机备用绑定，不会关闭他人的进程，也不会撤销服务器权限。

## 连接与切换

```powershell
& $check -Mode Check -NoOpen
& $check -Mode Sftp -NoOpen
& $check -Mode Status -NoOpen
& $check -Mode Tools -NoOpen
```

`-NoOpen` 禁止自动打开 RustDesk 窗口，仍会按需运行本人的 EasyTier 客户端。`Sftp` 只进入并核对个人 `cases` 目录，不上传测试文件。`Status` 只返回可见求解器及任务进程的数量，不查看他人的文件名或命令行。`Tools` 给出候选软件及其完整产品版本，不申请许可证。

- 查看 `transport`、`route`、`port`、`fallbackReason` 和 `tunnelOpened`。主线可用时直接使用。主线超时、查不到唯一的在线目标或已识别中继公钥不匹配时，停用本次主线路径，尝试独立的备用连接。发现多个候选目标、SSH 主机公钥、普通账号或本地配置异常时，停止并核实。绝不更新不明公钥。
- 只有新操作的只读检查允许换线。每次写入前复核同一份个人配对、有效期、主机公钥、端口和监听进程。正在传输的 TCP 会话无法迁到另一条线路。掉线后先用新连接查同一任务号。只有收到明确确认后才能提交新的计算。
- `TunnelNotConfigured` 表示还未绑定。`TunnelNotOpen` 表示未发现已开隧道。`TunnelPending` 表示等待旧窗口或本人认证。`RustDeskUpdatedRebind` 表示应重新核对官方程序。`MemberExpired` 表示需续期。`AuthenticationFailed`、`HostIdentityMismatch`、`UnexpectedListener` 或 `PairingChanged` 均需检查身份和配置，勿跳过。
- 只查连接时不必连续重试。没有得到备用通道许可时，继续使用可用的主线即可。不要为了测试断开 EasyTier、改 SSH 配置、换指纹或重启服务器。

## 单独传输

任务脚本已按当次核验结果传递 SSH 配置和端口。若单独传文件，先核实两端目录、空间、文件名和同名项目。仅在本人 `cases` 下的独立目录读写。以下示例只列目录，执行任何写入前同样重新校验连接。保留原文件，传后核验字节数和 SHA-256。不要把 `ssh lab-old` 的默认地址当作已选中的线路。

```powershell
. (Join-Path $tools 'LabMember.Common.ps1')
. (Join-Path $tools 'LabTransport.ps1')
$profileInfo = Get-LabProfile
$connection = Get-LabConnection $profileInfo -Mode Sftp -NoOpen
$port = Confirm-LabRoute $profileInfo $connection
$options = @(Get-LabConfigArgs $profileInfo)
$bin = Get-MemberPaths
'ls cases' | & $bin.sftp -P $port -S $bin.ssh -b - @options -o StrictHostKeyChecking=yes -o BatchMode=yes lab-old
```

技术依据见 [RustDesk 命令行](https://github.com/rustdesk/rustdesk/wiki/FAQ/#command-line)、[OpenSSH 主机密钥别名](https://man.openbsd.org/ssh_config.5#HostKeyAlias)和 [SFTP 端口参数](https://man.openbsd.org/sftp.1#P)。
