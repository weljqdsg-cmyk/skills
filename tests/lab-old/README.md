# 离线核验

在装有系统 OpenSSH 客户端及 .NET Framework 4.8 编译器的 Windows x64 电脑上，用 PowerShell 7.3 或以上从仓库根目录执行下列测试。无需服务器账户或网络连接。

```powershell
pwsh -NoProfile -File .\tests\lab-old\Test-Offline.ps1
pwsh -NoProfile -File .\Install-LabOld.ps1 -CheckOnly
```

第一项使用独立临时目录。可传入 `-Scratch` 指定现有本机目录。脚本检查 PowerShell 解析、组件完整性、合成的 OpenSSH 有效配置、主备路由、身份异常、回执、资源占用、小结果、命令参数和打包路径。仅运行 `ssh -G` 读取测试配置。C# 使用独立测试入口，不运行求解器，不修改任何技能、个人密钥、网络服务或 Windows 策略。

第二项只检查安装清单和当前 Codex 目录是否可升级。若已有定制版或内容变化，返回拒绝替换。更新公开客户端时须重新生成并审核按 UTF-8、LF 计算的依赖摘要和安装清单。不要把本机的绑定、登录数据、申请、回执、日志、算例或测试目录提交到仓库。

这些测试不能替代真实成员电脑验收。首次接入请在本人账户中用 `Test-LabOld.ps1 -Mode Sftp -NoOpen` 确认当次线路。待服务器空闲且获得使用许可后，才可用一次 `Probe` 验证该服务器的进程策略并按任务号重查。不要在他人计算时断网测试。
