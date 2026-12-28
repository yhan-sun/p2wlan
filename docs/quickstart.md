# 快速开始

## 准备 Control 服务

新安装的客户端不会预设服务器地址。开始前，请先向管理员获取 Control 地址，或参照[自托管指南](guides/self-hosting.md)自行部署一套。

## 安装并登录客户端

从 GitHub Releases 下载对应平台的安装包，或直接使用桌面端应用（Windows / macOS / Linux / Android）。

使用 Linux CLI 时，先配置 Control 地址并登录：

```bash
p2wlan config set control https://control.example.com
p2wlan login -u your-name
p2wlan account show
```

启动本机网络并查看状态：

```bash
p2wlan up
p2wlan status
p2wlan doctor
```

## 加入房间与测试连通

多账号互联时，加入或连接好友房间：

```bash
p2wlan room list
p2wlan room connect <房间号或房间 ID>
```

获得对端虚拟 IP 后，可直接通过 `ping` 或 SSH 等工具验证业务连通：

```bash
ping <对端虚拟 IP>
ssh <对端虚拟 IP>
```

P2WLAN 会探测局域网与 IPv6 / IPv4 UDP 直连，同时准备加密中继；新生成的配置默认在已配置、策略允许且对端已确认可用的加密中继就绪时承载首包，并在后台升级已确认的直连，可通过 `path-policy` 调整；需要中继兜底时须配置可用的 Relay 并选择允许使用中继的策略。

## 排查问题

遇到连接异常时，可以先收集版本与基础诊断信息：

```bash
p2wlan --version
p2wlan status --json
p2wlan doctor
p2wlan logs -f
```

更多排查步骤见[排障指南](guides/troubleshooting.md)。
