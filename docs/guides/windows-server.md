# Windows x64 服务端开发候选包

此候选 ZIP 包含 Windows x64 的 Control、Relay、配置生成器、数据库工具和 PowerShell 前台启动脚本，不需要 Docker、Go、Node.js 或 Windows 管理员权限来运行本机测试。它不是 Windows 服务安装器，不提供 SCM 自启动、系统级升级/卸载或公网生产部署验收；生产自托管请使用 Linux 与正式服务端发行包。

## 下载与校验

在 GitHub Actions 的「Windows Server Candidate」工作流中下载成功运行的 artifact，解开外层归档，得到 ZIP 与同名的 `.sha256` 文件。确认 SHA-256 一致，再解出 ZIP：

```powershell
$zip = '.\p2wlan-server-windows-amd64.zip'
$expected = (Get-Content -LiteralPath "$zip.sha256" -Raw).Split(' ')[0]
if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant() -ne $expected) {
    throw 'ZIP checksum mismatch'
}
Expand-Archive -LiteralPath $zip -DestinationPath .\p2wlan-server
Set-Location .\p2wlan-server
.\p2wlan-control.exe --version
.\p2wlan-relay.exe --version
```

两个程序报告的版本与提交应当和解压目录内 `BUILD-METADATA.txt` 一致。该候选包不提供 Authenticode 签名；校验摘要用于确认文件与所选工作流工件一致，不代表操作系统签名。

## 本机验证

在仅当前账号可写的目录中解包。生成一份新的开发配置；`config` 目录必须不存在，不会覆盖已有配置。此例将两个服务均绑定到本机，Relay 使用本机测试证书，不可作为公网证书。

```powershell
.\p2wlan-config.exe --output .\config --dev-localhost
```

在两个 PowerShell 窗口中分别进入上述解压目录，执行各自的命令：

```powershell
pwsh -NoProfile -File .\run-native.ps1 -Role control -ConfigDirectory .\config -BinaryDirectory .
```

```powershell
pwsh -NoProfile -File .\run-native.ps1 -Role relay -ConfigDirectory .\config -BinaryDirectory .
```

未安装 PowerShell 7 时，将命令中的 `pwsh` 替换为 Windows PowerShell 的 `powershell.exe`。受组织策略限制时，应遵守该策略，不要全局降低脚本执行保护。

在第三个窗口查看 Control 和 Relay 是否就绪：

```powershell
Invoke-RestMethod -Uri http://127.0.0.1:18080/health
Invoke-RestMethod -Uri http://127.0.0.1:18082/readyz
```

两个前台进程均使用各自窗口中的 Ctrl+C 停止。配置目录含本机私钥，`config/data` 含数据库；不要上传或分享整个目录。常规 Linux 生产部署参见仓库自托管指南。
