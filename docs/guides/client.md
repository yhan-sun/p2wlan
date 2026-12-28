# 客户端指南

桌面客户端、Android 应用与 Linux CLI 均通过同一套配置与诊断规范连接 Control 与 Relay；OpenWrt 路由器请使用专用原生安装包（详见 [OpenWrt 指南](openwrt.md)）。

## 安装与登录

建议从 GitHub Releases 下载对应平台的安装包。桌面与移动客户端需在登录页填写 Control 服务器地址并登录账号，Relay 节点与网络配置会自动下发。账号注册模式（公开、管理员审批、关闭）由 Control 管理员配置；待审批申请不会获得登录凭据，需管理员批准后使用原账号密码登录。被管理员禁用或封禁的账号不能登录；恢复后旧登录令牌、旧设备凭据和旧 Relay Ticket 不会恢复，需要重新登录并重新登记设备凭据。

使用 CLI 时的基本流程：

```bash
p2wlan config set control https://control.example.com
p2wlan login -u your-name
p2wlan up
p2wlan status
p2wlan down
```

登录与配置修改无需 `sudo`；仅在启动虚拟网卡、配置路由或安装系统服务时按平台提示完成授权（macOS/Windows/Linux 桌面端均在图形界面中引导）。

- **登录自启**：开启“设置 → 通用 → 登录时启动 P2WLAN”，让应用在用户登录桌面时打开，并在账号和本机就绪后尝试启动个人网络。若移动了应用安装路径，重新开关一次即可刷新路径。
- **打开应用时启动个人网络**：Windows、macOS、Linux 和 Android 可在“设置 → 通用”单独开启，默认关闭。账号有效且已完成本机设置时，每次重新打开应用只尝试一次，不会切换选中的房间、停止已连接的房间，或在恢复窗口时重启网络。Android 或 macOS 缺少已有授权时可在首页手动启动并授权；Windows 已安装的个人网络服务继续负责该网络的自启。
- **手动启动个人网络**：在上述平台，首页切换查看范围不会改变个人网络的启动目标。若有旧版房间占用了本机主连接，先明确断开该连接；独立运行的并行房间不需要断开。
- **检查更新**：客户端启动时及设置页“检查更新”会查询客户端正式 Release（`vX.Y.Z`），发现新版本后引导前往对应 Release 页面下载安装。

## 路径、路由与支持包

```bash
p2wlan doctor
p2wlan route verify
p2wlan route repair
p2wlan logs -f
```

定位问题后，可在桌面端“设置 → 诊断与关于”或 CLI 执行 `p2wlan support-bundle [--upload]` 生成并按需上传支持包。支持包默认保留脱敏后的启动与连接诊断摘要，请勿手动夹带密钥、私密配置或未脱敏敏感信息。

## 保护本地设备私钥

在支持的 CLI 环境下，可对本地保存的设备 X25519 / Ed25519 私钥启用密钥文件封装（Unix 上密钥文件需为绝对路径且权限设为 `0600` 或 `0400`，内容为 64 个十六进制字符）：

```bash
p2wlan down
p2wlan config protect-identity --key-file /secure/device-wrapping.key
p2wlan config show
p2wlan up
```

使用非默认配置时配合 `--config` 指定路径；若启用此封装，无人值守启动时须确保运行 daemon 的账户具备读取该密钥文件的权限。
