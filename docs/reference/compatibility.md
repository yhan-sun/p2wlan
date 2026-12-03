# 兼容性参考

| 平台 | 当前发布形态 | 说明 |
| --- | --- | --- |
| macOS 12+ Apple Silicon | DMG | 需要系统虚拟网卡（utun）与路由权限 |
| macOS 12+ Intel | DMG | 需要系统虚拟网卡（utun）与路由权限 |
| Windows x64 | 安装包 | 需要管理员权限与 Wintun 驱动 |
| Linux x64 | GUI、CLI/daemon 包 | CLI/daemon 适合无桌面服务器 |
| Linux arm64 | CLI/daemon 包 | 参见对应 Release 归档 |
| OpenWrt 24.10 / 25.12 ARM64、x86_64 | IPK / APK | [OpenWrt 节点指南](../guides/openwrt.md) |
| Android 7.0+ arm64 | APK | 使用系统 VPN 服务运行 |

当前公开支持范围为 Windows、macOS、Linux、OpenWrt 与 Android（iOS 暂未纳入公开支持）。

## 版本与升级说明

客户端（`vX.Y.Z`）与服务端（`server-vX.Y.Z`）使用独立的版本标签。定位问题或记录部署环境时，请分别保留客户端与服务端的完整标签及 commit SHA。

Hard↔Hard 协调打洞（`hh2`）由服务端下发的能力字段动态协商：只有当两端在当前注册中均支持 `hh2_pair_nomination` 与 `hh2_plan_v2` 时才会启用；与旧版本互通时自动沿用常规打洞与 Relay 回退路径。

## 已覆盖的 CI 验证范围

- **服务端**：Ubuntu 22.04 与 Windows 上运行 Go 单元测试及 Control/Relay 集成测试；Docker Compose 与 systemd 部署流程在 Ubuntu 22.04 环境验证，并在 Ubuntu 20.04 容器中检查静态二进制兼容。
- **客户端**：各平台构建与核心协议/NAT-sim 测试在 CI 运行；真实跨运营商 NAT、休眠唤醒与真机数据面仍以实测记录为准。
