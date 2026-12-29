# Codex 技能

[**旧服务器**](lab-old/SKILL.md) 只需一个入口 `$lab-old`。直接交代任务即可，Codex 会按目标使用 SSH 或 RustDeskMCP。

| 想做什么 | 示例 |
| --- | --- |
| 检查连接 | `$lab-old 旧服务器能连上吗？` |
| 后台计算 | `$lab-old 使用旧服务器上匹配的 Fluent 版本运行这个 journal，完成后取回日志和结果。` |
| 跟踪进度 | `$lab-old 看上次 MATLAB 任务的日志，先别重新运行。` |
| 查看桌面 | `$lab-old 看旧服务器桌面上的残差曲线，不要点击或修改设置。` |
| 两者配合 | `$lab-old 看这个算例的窗口，再把同一任务的最新日志取回来。` |

## 新成员直接发给 Codex

> 请从 https://github.com/weljqdsg-cmyk/skills/tree/main/lab-old 安装或更新完整的 lab-old 技能，保留已有配对。直接按新版 references/enrollment.md 运行 Join-LabOld.ps1 生成或复用接入申请，给我 LabOld.request.json 的可点击路径和 SHA-256 校验值。无需向我索取密码、地址或启动器。先不连接桌面，不提交计算。

把这个申请文件和校验值私发给管理员即可。批准后请把管理员给你的一个加密文件和校验消息交回同一台电脑上的 Codex。它会核对设备、准备连接程序并验证普通账户。首次联网获取 EasyTier 时选择安装包保存目录。管理员需要单独配置服务器账户。公开下载技能不授予服务器权限。

[首次接入与续期说明](lab-old/references/enrollment.md) · [后台计算与文件传输](lab-old/references/background.md)

## 安装与升级

1. 把 [lab-old](lab-old/) 整个目录放进当前用户的 `$CODEX_HOME/skills/`。未设置时使用 `%USERPROFILE%\.codex\skills\`。已有旧版时，先备份到技能目录外，再更新整份通用技能，检查 `scripts/Join-LabOld.ps1` 与 `references/enrollment.md` 都在。若遇到管理员专用的定制版，保留定制版。不要改动 `.ssh` 下的已有配对。安装后可直接执行申请脚本，如新技能尚未出现在列表里，重启 Codex 后再用 `$lab-old`。
2. 新成员使用 Windows x64、PowerShell 7.3 或以上版本及系统 OpenSSH 客户端。原有手工配对的工作站按[工作站配对要求](lab-old/SKILL.md#本机依赖)准备已有的 SSH 别名、普通账户、可信启动器及本机配置。已经使用本仓库通用配置的工作站可以沿用。单独输入 `$lab-old` 只检查连接。
3. **仅在需要查看或操作远端窗口时**，按[桌面配置说明](lab-old/references/desktop.md#首次绑定)准备第三方客户端并在本机确认目标。桌面可选，未配置时仍可通过 SSH 传文件和运行计算。

仓库访问权限和服务器权限分别管理。每位使用者都需要单独获准连接目标服务器，并自行完成认证。配置、登录凭据、设备绑定、日志和结果保留在用户电脑上。

后台工作时可关闭桌面窗口。本机需开机、联网、保持登录且不休眠。断连后先查原任务和检查点。任务号能在同一工作站、同一用户的不同 Work 中查询，新成员的结果位于个人目录的 LabOld 文件夹下，原配对结果位于本机启动器目录下，子目录均为 `计算任务\任务号\results`。详见[后台计算与文件传输](lab-old/references/background.md)。
