# P2WLAN 文档

这里汇总 P2WLAN 的使用指南、运维说明、技术参考与架构说明，面向终端用户、自托管部署者和贡献者。

## 从这里开始

- [快速开始](quickstart.md)：下载客户端、配置 Control、登录并验证连通。
- [客户端指南](guides/client.md)：客户端安装、系统服务、诊断与支持包。
- [Windows 远程开机](guides/remote-wake.md)：配置 Windows 目标机与局域网唤醒代理。
- [OpenWrt](guides/openwrt.md)：在 ARM64 / x86_64 路由器上运行节点。
- [房间指南](guides/rooms.md)：创建或加入好友房间，管理成员权限与多房间连接。
- [自托管指南](guides/self-hosting.md)：使用 Docker Compose 或原生 systemd 部署 Control 与 Relay。
- [飞牛 fnOS 自托管](guides/fnos.md)：在 NAS 上使用现有 Docker 部署 Control 与 Relay。
- [Windows x64 服务端候选包](guides/windows-server.md)：原生开发验证与本机运行。
- [升级与恢复](guides/upgrade-and-recovery.md)：版本升级、备份恢复与回滚操作。
- [运维指南](guides/operations.md)：日常服务管理、管理台排查、日志与证书维护。
- [排障指南](guides/troubleshooting.md)：按 Control、Relay、Direct 与本机路由定位常见故障。

## 参考手册

- [配置参考](reference/configuration.md)
- [CLI 参考](reference/cli.md)
- [网络参考](reference/networking.md)
- [兼容性参考](reference/compatibility.md)
- [发布契约](reference/release-contract.md)
- [路径可观测性](reference/path-observability.md)
- [界面设计与验收规范](reference/ui-design.md)

## 设计与架构

- [架构](explanation/architecture.md)
- [工程质量与架构边界](explanation/engineering-quality.md)
- [安全模型](explanation/security-model.md)
- [连接生命周期](explanation/connection-lifecycle.md)

## 维护约定

- 公共文档只记录当前已实现的行为、稳定规则和可复现命令；过程记录、测试流水与发布清单保存在 PR、Issue 或 Release 资产中。
- 示例统一使用 `example.com` 与占位符，禁止提交真实服务器地址、密钥、Token、个人路径或运行日志。
