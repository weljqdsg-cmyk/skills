# LabOld 2.0.0 · 旧服务器多人计算

在自己的 Windows 电脑上使用 `$lab-old`，让 Codex 经个人 SSH 账户上传算例、运行 Fluent 或 MATLAB、查看进度并取回小结果。新任务确认由服务器独立运行后，提交端电脑可以断网或关机。旧服务器必须持续开机，程序、许可证及计算文件也须保持可用。

[下载 Windows 接入助手](https://github.com/weljqdsg-cmyk/skills/releases/download/lab-old-client-v2.0.0/LabOld-Client-Win64.zip) · [下载轻量技能包](https://github.com/weljqdsg-cmyk/skills/releases/download/lab-old-client-v2.0.0/lab-old-2.0.0.zip) · [查看更新说明和校验值](https://github.com/weljqdsg-cmyk/skills/releases/tag/lab-old-client-v2.0.0)

## 选一种安装方式

- **Windows 新成员或旧版助手用户**。完整解压 `LabOld-Client-Win64.zip`，以本人普通账户运行“开始接入.exe”。新成员点“部署并生成申请”。已用 1.0.0 的成员点“升级并保留配对”。启动器为自编未签名程序。若系统拦截，请停止并核实来源。GitHub 自动生成的源码压缩包不含桌面程序。
- **已有 Codex 和 PowerShell 7.3 以上版本**。完整解压 `lab-old-2.0.0.zip`，在解压目录运行 `pwsh -NoProfile -File .\Install-LabOld.ps1`，或把下一段话发给本机 Codex。安装器只更新未修改的公开旧版，备份到 `$CODEX_HOME\lab-old-backups`，保留定制版、个人凭据和算例。没设置 `CODEX_HOME` 时使用 `%USERPROFILE%\.codex`。如果看不到新技能，重新打开 Codex。

> 请从 https://github.com/weljqdsg-cmyk/skills 安装或升级 lab-old 多人版。先核对发布页校验值，运行 Install-LabOld.ps1 -CheckOnly 后再安装。保留已有配对和任务。新成员按接入说明生成申请，给我申请文件路径和校验值。已有授权就只读检查 SSH 和 SFTP，告诉我实际线路。不要打开桌面或提交算例。

## 首次接入

1. 把 `LabOld.request.json` 和对应的 SHA-256 私发给管理员。收到本人专属的 `.labold` 回执后，在原电脑和原 Windows 账户导入，通过可信渠道核对回执校验值。**下载程序不授予服务器权限**。每位成员使用自己的账户和私钥。
2. 点“检查连接”。正常使用时优先 EasyTier。需要备用通道的成员须单独取得 RustDesk 端口转发许可。本人先打开从 `127.0.0.1:22024` 到远端 `127.0.0.1:22` 的隧道，再点“绑定备用线路”。如同意在需要时自动打开隧道，可在本机填入已核对的公共服务设备号。认证在 RustDesk 内完成，无需分享桌面密码。
3. 后续每次操作自动选线。普通连接故障可以切换，SSH 主机公钥或账号异常会停止。连接断开不会自动重投算例。绑定备用线路不会授予桌面控制权。

## 可以直接对 Codex 说

| 目标 | 指令 |
| --- | --- |
| 只读检查 | `$lab-old 看我的 SSH、SFTP 和计算软件版本，别开窗口，别提交。` |
| 提交自己的计算 | `$lab-old 核对这个项目的版本和输入。服务器空闲时按已确认核数提交独立计算，告诉我任务号和能否关机。` |
| 重连 | `$lab-old 找回这个项目上次的任务，查进度，下载日志和小结果，不要重新提交。` |

**关机前**，要求同时看到 `handoff=ServerRunning` 和 `canDisconnect=true`。只有成功提交、独立进程和求解器仍在运行、原提交会话已结束且新连接读回匹配回执时才给出该状态。`Completed` 表示已完成运行，仍需检查结果。未确认时按任务号查 `Status`。旧版 `lc-` 任务仍按原方式保持在线，升级不会接管或重启它们。

程序以独立账户和目录隔离成员。上传前和服务器启动时检查现有求解器，遇到占用会返回 `SERVER_BUSY`，不会强行结束、挂起或修改其他任务。它不提供许可管理、排队调度或服务器重启后的自动续算。

[接入与续期](lab-old/references/enrollment.md) · [双线路和排错](lab-old/references/routes.md) · [独立计算和取结果](lab-old/references/background.md) · [个人同步](lab-old/references/sync.md) · [技能入口](lab-old/SKILL.md) · [离线测试](tests/lab-old/README.md)
