# 运维指南

## 服务管理

常用服务端管理命令（原生 systemd 部署）：

```bash
sudo p2wlan-server status --service all
sudo p2wlan-server start --service all
sudo p2wlan-server stop --service all
sudo p2wlan-server restart --service all
sudo p2wlan-server check --service all
sudo p2wlan-server doctor --service all
```

- `check` 检查 Control `/health` 与 Relay `/readyz`（要求吊销列表已正常同步）。
- `doctor` 额外巡检发布包完整性、systemd 单元、管理台凭据、支持日志目录权限、SQLite 数据库一致性、TLS 文件与磁盘空间。

## 管理控制台

在 Control 配置独立的 `CONTROL_ADMIN_TOKEN`（至少 32 个字符）并重启后，即可在同一 HTTPS 入口下的 `/admin/` 访问运维管理台；未配置时 `/admin` 返回 `404`。管理台只读视图使用 `CONTROL_ADMIN_TOKEN` 或配置的管理员账号密码；注册审批和账号禁用/恢复/封禁必须额外配置独立的 `CONTROL_REGISTRATION_ADMIN_TOKEN` 与 `CONTROL_REGISTRATION_ADMIN_NAME`，只读令牌不能执行写操作，详见[配置参考](../reference/configuration.md)。

- **登录与会话**：支持以配置的管理令牌或管理员账号密码登录，会话在当前标签页有效期 1 小时，Control 重启后需重新登录。
- **概览与资源**：首页展示近期异常连接摘要；资源区按账号、设备、网络与房间分页浏览（支持游标分页与条件筛选），可按需展开账号与网络的成员/关系图（默认摘要视图按需加载，避免大图卡顿）。账号列表和详情显示正常/已禁用/已封禁状态。
- **账号访问控制**：在账号详情页输入独立写令牌后，可禁用、恢复或封禁账号；破坏性动作需要二次确认。禁用/封禁会撤销该账号所有设备的凭据、已签发 Relay Ticket 和 Control 会话，并关闭活动 Control WebSocket；已鉴权但尚未登记的交错连接会在加入信令 Hub 前再次校验并拒绝，且不会中断恢复后的新会话。恢复不会复活旧凭据或旧 Ticket，用户需要重新登录并登记新凭据。写请求被拒绝或冲突时，界面保留当前状态并提示刷新/重试。
- **操作日志**：导航「运维 → 操作日志」只读查看管理员写操作记录（`GET /admin/api/v1/audit`），显示动作、执行者、目标 ID、结果和时间；记录不包含邮箱、密码、审批码、设备凭据或 Relay Ticket。数据库保留最近 10,000 条，审批记录与账号状态操作共用同一日志。

### 连接排障与健康趋势

管理台 **连接排障** 工作区提供四类只读视图：

- **待关注（Needs attention）**：由 `/admin/api/v1/connection-health` 按选定窗口（默认 1 小时，支持 1h / 6h / 24h，范围 `60–86400` 秒）实时归纳 5 类关注信号：
  - `reporter_offline`：上报设备心跳已离线；
  - `stale_observation`：上报端在线但路径快照已过期；
  - `no_active_path`：设备在线但尚无已确认路径；
  - `frequent_path_switching`：窗口内 Direct↔Relay 切换达到 4 次及以上；
  - `repeated_path_failures`：窗口内出现 3 次及以上显式路径失败。
- **全部观测与详情（Connections）**：按 `A → B` 单向展示最新路径、状态年龄、最近验证 RTT 及至多 50 条迁移时间线，便于对照双向链路状态。
- **连接拓扑（Live Topology）**：选择单个网络后可直观查看节点间的 Direct / Relay 实时连通关系，默认只突出有效观测。
- **历史趋势（Connection Trends）**：基于 `connection_metric_hourly` 统计最多 720 小时（30 天）的路径采样分布、切换/故障计数与验证延迟分位趋势。

> [!NOTE]
> Relay 是正常的可用传输路径，不会单纯因为当前走 Relay 而触发故障告警。

账号撤销的 Relay 传播取决于 `RELAY_REVOCATION_POLL_INTERVAL` 和撤权 feed 的可用性：feed 同步后 Relay 拒绝已撤销凭据/Ticket 并关闭对应中继连接；feed 不可用或过期时 Relay 按 fail-closed 拒绝新票据并关闭票据认证连接。已建立的 Direct WireGuard 直连会话不经过 Control/Relay，不会被服务端主动终止。

## 日志与证书

服务端日志目录默认设置严格权限并独立于工作目录；排查问题时可通过以下命令或系统服务日志查看：

```bash
sudo journalctl -u p2wlan-control -u p2wlan-relay -f
sudo docker compose logs -f control relay
```

证书维护：

- 通过自动申请接入的 HTTPS 证书由系统 Certbot 定时器自动续期。Docker 触发 Relay / Edge 更新；原生模式仅更新当前部署的证书，重启活动 Relay 并重载活动 nginx，可用 `sudo certbot renew --dry-run` 验证；
- 自带证书（`--tls-mode files`）更新 `config/tls.crt` 与 `config/tls.key` 后，需重启对应服务（`sudo docker compose restart relay` 或 `sudo p2wlan-server restart --service relay`）使新证书生效。

## 数据保护

定期通过 `p2wlan-server backup`（systemd）或 `p2wlan-db`（Docker）备份 SQLite 数据库；日志默认对密钥与凭据执行脱敏，请勿将管理令牌、JWT 密钥或私钥写入公开日志或命令行历史。
