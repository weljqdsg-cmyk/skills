# 首次接入旧服务器

适用于新成员的 Windows 工作站。已有配对继续使用原配置。GitHub 提供接入程序，服务器管理员决定允许哪个成员连接。新成员默认只获得 SSH 后台计算权限。

## 安装和升级

通过 Windows 版助手或完整的轻量技能包安装。新版安装器只接收未被修改的 GitHub 原版或 1.0.0 Windows 成员版，升级前备份整个旧技能目录。不要覆盖管理员版、其他人的配对或定制脚本。若旧任务依赖原连接，保持工作站在线。新版不会改动正在运行的作业。

## 生成申请

用户说“部署旧服务器”“申请接入”“刚安装”时，先检查本机，缺少配对时走本流程。不要再要求用户手工寻找 EasyTier 配置、启动器、可信公钥或服务器地址。Windows x64 需要 PowerShell 7.3 及以上版本和系统 OpenSSH 客户端。优先使用 Codex 自带的 PowerShell。若用户在受管理环境，按正常权限流程使用本人 Windows 账户。沙箱临时账户生成的密钥在日常桌面上不可用。

```powershell
$homeBase = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$dir = Join-Path $homeBase 'skills\lab-old\scripts'
$join = Join-Path $dir 'Join-LabOld.ps1'
& $join -Action Status
```

- `new` 且用户已要求安装并部署时，执行下方命令。只要求查看状态就不生成密钥。
- `waiting_for_approval` 或 `renewal_required` 时执行 `Prepare` 取回同一份可分享申请，密钥不变。`already_configured` 时沿用原配对。`imported` 时先验收连接。不要重新生成或覆盖密钥。
- 缺少系统组件时说明缺哪一项，继续其他可行的检查。不要用假配置跳过验证。

```powershell
& $join -Action Prepare
```

脚本在当前用户的 `%USERPROFILE%\.ssh\lab-old-member` 下建立受 Windows 权限保护的目录，生成一对本机专用的 Ed25519 SSH 密钥和一份接收邀请的公开证书。为支持无人值守计算，SSH 私钥未设置额外口令，依赖个人 Windows 账户、文件权限和设备保护。接收邀请的私钥由 Windows DPAPI 保护。请使用自己独立、可信的账户。不要在多人共用的同一 Windows 登录账户下配置。

**给用户一个可点击的申请文件路径**，附上 `requestSha256`。只需将 `LabOld.request.json` 以及校验值私发给管理员。无需粘贴申请内容。文件里只有版本、随机申请编号、SSH 公钥和接收证书。不要上传到仓库或公开议题。私钥、DPAPI 文件及完整文件夹只留在本地。等待管理员确认期间，清楚说明“已生成申请，尚未授权”。此时不要连接或安装桌面程序。

`Prepare` 返回的是 `%USERPROFILE%\LabOld\Requests\摘要前16位\LabOld.request.json`，这个子目录专用于分享申请，无需打开 `.ssh`。若同名申请被改动，保留现场并核对摘要。

## 收到批准

请用户提供管理员通过可信渠道发来的 `.labold` 文件路径和 64 位 SHA-256 校验值。通过受信的同一管理员核对来源，尤其是首次安装的主机公钥和中继身份。地址和固定中继公钥只从校验通过的回执导入，不从公开节点列表替换。仅凭附件自行计算的摘要不能验证来源。校验值可以直接贴给 Codex，勿贴配置内容。

使用用户指定位置保存官方 EasyTier 2.7.2 x64 ZIP。已有对应压缩包可直接使用。需要联网获取时，按本人指定或当前工作区约定的下载目录传入 `-DownloadDirectory`，未选目录时不下载。安装脚本校验原包、两个 EXE 和一个 DLL 的 SHA-256，只解出所需文件，保存在个人配对目录。不安装服务，不要求额外的全局 SSH 别名，不修改原来的 SSH 配置。导入不会自动连接。

```powershell
# 在新 PowerShell 进程中先重新定义上文的 $dir 和 $join
$approve = @{ Action='Import'; Approval=$approvalFile; ApprovalSha256=$adminSha256 }
# 以下两种方式选一种
& $join @approve -Archive $existingZip
# & $join @approve -DownloadDirectory $approvedFolder
```

导入失败时保留原申请。若摘要、主机身份或设备不匹配，暂停并联系管理员。需要续期时让管理员重新签发给原申请。旧版 EasyTier 进程仍运行时，先确认相关工作已完全结束，再结束自己这个成员专用进程或在下次登录后使用新配置。不要批量终止进程。

## 连接验收

```powershell
$check = Join-Path $dir 'Test-LabOld.ps1'
& $check -Mode Local
& $check -Mode Sftp -NoOpen
```

核对普通账户、目录和返回的 `ssh=OK`。客户端使用系统 OpenSSH 的独立配置文件，只有连接检查或远端操作才启动本工作站的 EasyTier，TCP 转发与管理接口限本机环回。用户安装后要求做连通性验收时仅作上述检查，未明确要求不要提交算例或开启桌面。后台任务的启动和取回流程见[后台计算](background.md)。

若 SSH 已通过但计算软件不可用，使用 `-Mode Tools` 检查新账户能看到的程序路径和版本。许可证是否可用需要另外核对。首次部署只验 SSH 不代表求解已验证。若旧服务器组网服务重启、凭据到期或管理员撤销后连接失败，让管理员检查原授权并按需续期。此流程不授予 RustDesk 桌面权限。

备用线路单独授权。已取得端口转发许可的成员按[双线路和校验](routes.md)绑定本机 RustDesk，主线路线不可用也能直接绑定。绑定成功后用 SFTP 只读检查。其他成员无需开启桌面控制或修改服务器设置。
