# 桌面操作

## 首次绑定

仅供有权操作这台旧服务器的用户在自己的 Windows 工作站上执行。仅使用 SSH 时可以跳过整个桌面设置。请先完成[本机依赖](../SKILL.md#本机依赖)，确认 `Test-LabOld.ps1 -Mode Check` 返回的主机与普通账户符合预期。设备号由使用者在可信的服务器界面核对，脚本无法从 SSH 身份自动推断设备号。

1. 本仓库适配 [RustDeskMCP v1.4.6-mcp.1 的 Windows x64 便携版](https://github.com/YaoxinCS/RustdeskMCP/releases/tag/v1.4.6-mcp.1)。这是第三方改版，主程序和核心 DLL 未签名。先确认来源并遵守所在机构的软件使用要求。下载前由用户选择本机目录，下文用 `D:\Example\RustDeskMCP` 举例。无需在服务器上安装改版。
2. 保留原始发行 ZIP，完整解压。不要只复制 EXE。根目录下应有以下相对路径。

```text
packages\RustDeskMCP-windows-x64-v1.4.6.zip
v1.4.6-mcp.1\RustDeskMCP\RustDeskMCP.exe
v1.4.6-mcp.1\RustDeskMCP\librustdesk.dll
```

3. 在本机 PowerShell 中由使用者本人完成一次绑定。把示例路径换成实际目录。只在本机输入已核对的 9 位数字设备号，核对提示中的 SSH 主机及设备尾号后再输入 `BIND`。不要在这里填写远程密码，也不要把这些信息发到聊天中。

```powershell
$codexRoot = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$dir = Join-Path $codexRoot 'skills\lab-old\scripts'
$d = Join-Path $dir 'Invoke-LabDesktop.ps1'
& $d -Action Bind -DesktopRoot 'D:\Example\RustDeskMCP'
```

这个步骤核验原始压缩包的 SHA-256 及 100 个解压文件，并把设备号、目标与程序路径保存在当前 Windows 用户保护的 `%LOCALAPPDATA%\LabOldDesktop\binding-v1.bin`。绑定不发起远程会话，也不修改 RustDesk 权限。已有绑定不会自动覆盖。换设备或变更安装路径时，先确认旧会话已结束并备份原绑定到个人安全位置，再由使用者重新绑定。请勿复制别人的绑定。

4. 由用户启动上述 RustDeskMCP。在“设置 → 安全 → 权限”中核对 `Enable MCP agent` 或 `Enable MCP server`。仅按需要启用，保留本机环回监听。其他本机进程也可能访问这个接口，闲置时从托盘退出该便携版。认证、密码和管理员确认全部在应用内由用户本人完成。

## 连接与核对

在新 PowerShell 会话中按下列方式定位脚本。只检查是否可用时执行 `Check`。状态 `not_paired` 表示尚未完成本机桌面绑定，`not_running` 表示客户端未运行，`disabled` 表示接口未启用。桌面准备和 SSH 连接分别报告，不将 MCP 握手当成已取得远端画面。

```powershell
$codexRoot = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$d = Join-Path $codexRoot 'skills\lab-old\scripts\Invoke-LabDesktop.ps1'
& $d -Action Check
```

1. 预期 `ssh=OK`、`peerBound=true`、`package=verified_100_files`、`mcp=ready`。脚本检查旧服务器 SSH 身份、本地受保护的目标绑定、安装清单和监听者。SSH 握手不证明屏幕上的机器身份，仍要核对用户确认的目标与画面。任何身份、包或端口不匹配均停止桌面动作。
2. 只使用绑定的第三方程序，原版 RustDesk 可以同时运行。若状态与开关外观不一致，以 `Check` 的返回为准，不自动修改安全配置、绕过系统拦截或安装服务。
3. 用户需要查看或操作桌面时，用 `$session = & $d -Action Open | ConvertFrom-Json` 发起或关联指定设备的可见会话。仅在该目标明确需要走公共服务器且用户同意时尝试 `-Public`。若显示 `check_in_app_auth` 或 `opening`，先看连接窗口状态，认证仅由用户在 RustDeskMCP 内完成。不要收集或传递远程密码、验证码、密钥，不要重复开启连接。保留这次返回的 `$ctx = $session.context`，在后续每条命令中加 `-Context $ctx`。不要将会话标识发给其他对话或用户。
4. 认证后先执行 `& $d -Action Frame -Context $ctx` 取得尺寸及屏幕序号，此命令不会展示图片。多屏需要改选时，使用返回的序号执行 `& $d -Action Display -Context $ctx -Display 0`，随后重新取帧。屏幕上有登录、私人内容或无关应用时，让用户先切至预期窗口。不同 Work 不得共用待执行的输入。
5. 本机 `%LOCALAPPDATA%\LabOldDesktop` 保存受当前用户保护的设备绑定及短期会话状态。不要上传这些文件。脚本每次 Open 建立新操作上下文，重启客户端或一小时后重新 Open。脚本不自动保存画面。刚使用的桌面由当前对话持有。另一个对话应等本次 Forget，或协调后在空闲两分钟后再 Open。每次 Open 会废止前一次输入票据。

## 看清后执行一次

通过 `Frame -Image` 取得 **远端** PNG。在工具内部解析 JSON，取出 `png` 交给支持图片的显示工具，不将原始 base64 或私有图像写进日志。返回的 `ticket` 限一次输入、90 秒内使用。角色或窗口不明确就不输入。若目标是聊天、命令行、认证、权限、安全设置、管理员提示、交易或敏感操作，将相应步骤交给用户。

```powershell
$frame = & $d -Action Frame -Context $ctx -Image -PreviewWidth 1000 | ConvertFrom-Json
# 原尺寸查看小块范围时，可改用 -Image -Crop 0,0,640,260
# 检查实际图片后才按所见位置选一种操作。每次输入后重新取图。
& $d -Action Click -Context $ctx -Ticket $frame.ticket -X $x -Y $y
```

在支持 `functions.exec` 的会话内，用下例在内存里把远端画面交给视觉工具。将返回的 context 只存于本次执行环境，例如 `store("oldDeskScope", session.context)`。让 `exec_command` 在本机登录账户下运行，遵守实际沙箱边界。不要把工具返回的整个 output 打印到文本里。

```javascript
const key = load("oldDeskScope")
if (!/^[a-f0-9]{32}$/.test(key)) throw Error("先在本对话 Open")
const cmd = "$base=if($env:CODEX_HOME){$env:CODEX_HOME}else{Join-Path $HOME '.codex'}; & (Join-Path $base 'skills/lab-old/scripts/Invoke-LabDesktop.ps1') -Action Frame -Context " + key + " -Image -PreviewWidth 1000"
let r = await tools.exec_command({cmd, max_output_tokens: 2000000, yield_time_ms: 25000})
if (r.session_id) r = await tools.write_stdin({session_id:r.session_id,chars:"",max_output_tokens:2000000,yield_time_ms:15000})
if (r.exit_code !== 0) throw Error("未取得画面，先只读检查")
const frame = JSON.parse(r.output)
if (!frame.png) throw Error("画面未就绪")
store("oldDeskTicket", frame.ticket)
text([frame.width, frame.height, frame.region])
image("data:image/png;base64," + frame.png)
```

坐标用原始远端像素。预览图缩放时先按比例换算并加上裁剪区左上角。每一次 `Frame` 会使上一张的票据失效。只在已核对的普通业务窗口里进行可逆、明确的操作。脚本可用 `-Action Text -Text 'LAB-TEST'` 发送短的非敏感单行文字，或 `-Action Key -Key Undo` 等有限按键，同样需要新的 `-Ticket`。不要盲点、盲输、尝试执行命令、锁住用户输入、绕过认证或处理提权。后台任务按[后台计算与文件传输](background.md)操作。

`sent=true` 只表示接口接收。重新取帧检查画面是否真的变化。帧变化检查只能发现部分变化，不能替代人工判断焦点。若用户移动鼠标、其他 Work 操作、窗口变化、接口超时或断连，先停下并确认结果，禁止自动重发。测试优先用远端新建且最大化的空白记事本，先核对远端进程，再点编辑区、写一条随机标记、核对、撤销自己的标记并确认恢复。不要保存或关闭用户文档。

结束后 `& $d -Action Forget -Context $ctx` 只清除此技能的本机会话记录。该版本无关闭远端窗口的 MCP 工具，提醒用户关闭本次桌面会话，闲置时退出第三方版。不要退出原版、断开 SSH 或停止服务器上的计算。此应用本机接口无独立令牌，其他本机程序也可能访问，技能的限制只约束该脚本。
