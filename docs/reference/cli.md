# CLI 参考

| 命令 | 作用 |
| --- | --- |
| `p2wlan config set control URL` | 设置 Control 地址 |
| `p2wlan config show` | 查看当前非敏感配置 |
| `p2wlan login -u USER` | 登录或注册当前账号 |
| `p2wlan account show` | 查看当前登录账号信息 |
| `p2wlan up` / `p2wlan down` | 启动或停止本机网络 |
| `p2wlan status [--json]` | 查看本机与对端连接状态 |
| `p2wlan status --resources` | 读取已启用的软件缓冲观测 JSON（与 `--json` 互斥） |
| `p2wlan config set resource-capture true / false` | 设置下次启动 daemon 时是否开启软件缓冲观测（默认关闭） |
| `p2wlan doctor` | 输出本地诊断检查摘要 |
| `p2wlan room list` | 列出已加入的房间 |
| `p2wlan room connect ID` | 连接指定房间 |
| `p2wlan room disconnect ID` | 断开指定房间 |
| `p2wlan wake send --mac MAC [--interface IFACE]` | 在本机局域网发送 Wake-on-LAN 魔术包 |
| `p2wlan wake status` | 查看当前远程开机代理与目标登记状态 |
| `p2wlan wake proxy on / off` | 开关远程开机代理（重启 daemon 后生效） |
| `p2wlan config set wake-allow-remote true / false` | 允许或禁止这台 Windows 设备被远程唤醒（重启 daemon 后生效） |
| `p2wlan config set wake-proxy-interface IFACE` | 指定发送唤醒包的 LAN 网卡，设为 `unset` 恢复自动选择 |
| `p2wlan wake target add --name NAME --mac MAC [--network ID]` | 在 Control 登记支持远程开机的目标 MAC |
| `p2wlan wake target list [--network ID]` | 列出可唤醒的手工登记目标 |
| `p2wlan wake target remove ID` | 删除手工登记目标 |
| `p2wlan service install --migrate-identity` | 在 Windows 安装开机自启系统服务并迁移当前设备身份 |
| `p2wlan service status / uninstall` | 查询或卸载 Windows 系统服务 |
| `p2wlan route verify / repair` | 校验或修复本机路由 |
| `p2wlan logs -f` | 实时查看 daemon 日志 |
| `p2wlan support-bundle` | 在本地生成排障支持包 |
| `p2wlan support-bundle --upload` | 上传本次排障支持包 |
| `p2wlan update` | 按当前安装方式检查并更新客户端 |

完整参数与选项请以 `p2wlan --help` 及对应子命令 `--help` 为准。登录、配置修改与状态查询以普通用户运行即可；创建虚拟网卡、维护路由与安装系统服务按平台需要管理员权限。

## 诊断接口

- `GET /wake`：使用本地诊断 Token 查询远程开机代理与目标登记状态（详见 [Windows 远程开机](../guides/remote-wake.md)）。
- `GET /status/peer/<node_id>`：读取指定对端的实时快照；连接表短暂争用时有界等待，持续争用返回 `503`（`peer_snapshot_busy`），确认不存在时返回 `404`。
