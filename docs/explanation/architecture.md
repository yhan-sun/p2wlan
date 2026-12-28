# 架构

P2WLAN 将控制面、数据面与中继服务清晰分离：

- **Control Plane（Go + SQLite）**：负责账号认证与状态（正常/已禁用/已封禁、会话 epoch）、设备登记与凭据签发、虚拟 IP 分配、房间管理、信令转发、Relay 目录分发与撤权 feed，存储脱敏管理员操作日志，以及客户端上报的活动路径快照与有限历史；WebSocket 在登记进信令 Hub 前按设备会话围栏重新校验凭据/账号权限，并与账号撤权断连串行。
- **Rust Client / Daemon**：负责虚拟网卡（TUN/utun/Wintun）、系统路由、WireGuard 加密会话、NAT 穿透、Direct/Relay 路径切换与本地诊断接口；daemon 是运行时网络状态的唯一数据源。
- **Relay（Go）**：校验证书与短期票据后转发加密数据包，始终只接触密文，无法解密业务流量。
- **Flutter 应用与 CLI**：桌面端与移动端界面基于 Flutter 构建；CLI 与之共用同一套 daemon 控制及诊断能力。
- **Admin UI（`server/admin-ui`）**：面向自托管管理员的管理控制台，默认只读；注册审批与账号禁用/恢复/封禁需要独立的写令牌授权。源码采用 React/TypeScript/Vite 开发，构建后随 Control 服务端二进制及镜像一并发布。

## 管理控制台与客户端分工

- 终端用户流程（登录、设备查看、好友房间、连接控制、远程开机、排障）都在 Flutter 客户端或 CLI 中完成。
- 服务端 Admin UI 提供只读运维视图（Overview、Networks、Devices、Rooms、Connections、Logs、Audit 等），在服务端显式启用 `CONTROL_ADMIN_TOKEN` 后访问；注册审批和账号状态操作在独立写令牌配置后启用，操作记录进入只读操作日志。
- 管理员视图通过版本化的 `path_telemetry_v1` 快照查看设备路径、健康度与近期迁移趋势，由服务端对脱敏后的事件和设备关系做只读展示，方便快速定位跨端连通问题。
