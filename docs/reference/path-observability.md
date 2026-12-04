# 路径可观测性参考

本文说明 P2WLAN 客户端、本地诊断端点与 Control 管理台之间共享的路径状态与性能观测口径。

## 本地路径状态模型

- daemon 是本机所有对端路径状态的唯一权威所有者，唯一状态迁移入口为 `commit_path_transition`。
- 每个对端最多保留最近 `32` 条状态转换记录（对应时间线环上限）；当事件被环形缓冲淘汰时，全局汇总指标（包括 `control_reconnect_counter_survives_timeline_eviction` 契约要求跟踪的 `control_reconnects`）仍从持久化计数器准确读取，不因时间线淘汰而丢失。
- `/status` 中的核心状态字段包含 `schema_version`、`network_generation`、`peer_session_generation`、`remote_candidate_epoch`、`lifecycle`、`current_path`、`previous_path`、`transition_reason`、`last_path_change_reason`、`path_age_ms`、`first_direct_commit_age_ms`、`direct_state`、`relay_state`、`recovery_state`、`selected_path_mtu` 与 `selected_udp_datagram_size`。
- 启动本地诊断接口时，已认证的 `GET /status` 响应附带进程内递增的 `X-P2WLAN-Status-Request-ID` 响应头，便于关联同主机请求耗时与状态快照；本地请求记录不写入认证凭据或敏感载体。

## 固定指标与直方图口径

`stats.path_observability` 保持静态指标集合（不将 `peer_id`、`endpoint`、`ip`、`session_id` 或 `error_text` 作为动态标签）：

- 迁移与事件计数：`accepted_transitions`、`accepted_observations`、`duplicate_events`、`rejected_transitions`、`path_changes`、`dropped_transition_events`
- 路径建链与维护：`direct_attempts`、`direct_retries`、`direct_validations`、`direct_successes`、`direct_failures`、`validation_failures`、`relay_confirmations`、`relay_fallbacks`、`relay_failures`、`candidate_refreshes`、`control_reconnects`、`network_generation_changes`、`lifecycle_resets`、`dplpmtud_changes`
- 资源与时延分布：`active_tasks`、`active_sockets`、`direct_time_to_connect_ms`

其中直连建链耗时直方图 `direct_time_to_connect_ms` 采用固定桶边界 `50, 100, 250, 500, 1000, 3000, 10000, 30000` 毫秒及 1 个溢出桶；`PATH_OBSERVABILITY_SCHEMA_VERSION` 用于跨版本兼容识别。

此外，当对端开启了 `udp_endpoint_receipts` 时，`peers[].udp_session_endpoints` 展示近期由会话密钥认证的远端可见来源与本机收包端点；`peers[].traversal_plan` 与 `peers[].remote_nat_profile_fresh` 辅助诊断当前打洞策略与资料时效。

## 本地数据面采样

`dataplane_profile` 与 `dataplane_profile_summary`（`profile_schema_version=2`）以 `1/64` 的固定频率对各 userspace 阶段采样，分别在 `latest_samples` 窗口内保留最多 `512` 条记录并输出 `p50`、`p95`、`p99`、`max`（按 `unit=microseconds|count|bytes` 区分）。采样与限频告警只反映本机各处理阶段排队及耗时分布，不参与实际路径决策。

### 设备测速的接收丢包率

测速结果可选返回 `receive_loss`（`expected_packets`、`missing_packets`）。它是测速期间同一对端、同一条已验证 UDP 直连上，本机接收序列的缺口估算，使用纠错恢复前的数据，不代表上传丢包或 TCP 重传。现有重排窗口尚未确认的序列不入样本，测速不会另发丢包探测。至少需要 64 个已确认的序列位置；数据不足、不支持该观测或测量期间路径/会话变化时，不返回此字段。界面显示「—」而不是 0%。

## 软件缓冲资源观测

执行以下配置并重启对应 daemon 后，可通过 `p2wlan status --resources` 读取内部队列与缓冲驻留快照：

```bash
p2wlan config set resource-capture true
p2wlan status --resources
```

该功能默认关闭；开启后将采集 Actor FIFO、`udp_reader_storage`、`tun_reader_storage` 及接收各处理阶段的缓冲占用与 lease 状态，并以 `coherent` / `valid` 标志提示整组读数是否处于同一稳定 revision。

## 活动路径遥测契约（path_telemetry_v1）

daemon 通过异步 sidecar（优先复用 WebSocket 信令，断连时回退 `POST /api/v1/telemetry/paths`）向 Control 上报路径事实：

- **零隐私泄露**：载荷只包含抽象状态（`direct`、`relay`、`none`）、封闭原因码集合与汇总统计，严禁上传任何 IP、端口、NAT 候选、密钥或业务数据。
- **有界性与持久化**：daemon 脏对端队列上限 128 个节点、单批最多 32 条观测（<= 64 KiB JSON）；Control 校验 `registration_seq` 与房间授权后写入 `peer_path_observations`（最新快照）及 `peer_path_transitions`（每对有向关系最多 50 条历史）。
- **管理台健康与趋势**：
  - Admin Connections 保持有向独立视图，默认仅以活动样式显示 `fresh=true` 的观测；
  - Connection Health 在查询时基于近期历史（默认 3600 秒窗口，每方向 >=4 次切换标为 `frequent_path_switching`，>=3 次故障标为 `repeated_path_failures`）派生只读关注信号；
  - `connection_metric_hourly` 保存最多 720 小时（30 天）的逐网络聚合样本，可通过 `GET /admin/api/v1/connection-trends` 查询，未产生流量的时段自动补零返回。
