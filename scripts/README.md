# P2WLAN 脚本目录

按职责维护自托管部署、双机实测与 NAT 仿真测试脚本。

## 主要入口

| 入口 | 用途 | 是否真实双机 | 说明 |
|---|---|---:|---|
| `dual-end/mini-air-smoke.sh` | Mini/Air 真实 daemon、真实 TUN、Direct/relay 验收 | 是 | 需显式设置授权环境变量 |
| `dual-end/dual-end-smoke.sh` | 本机 loopback 双 daemon 冷启动回归 | 否 | 使用本地 control/STUN，默认禁用 TUN |
| `dual-end/field-gate-verify.sh` | 只读分析已有双机 artifact | 否 | 解析日志与状态快照 |
| `dual-end/run-ab-sequence.sh` | compat 3 轮、strict preflight 3 轮、strict acceptance 10 轮 | 是 | 需显式提供 control、network 与 baseline |
| `nat-sim/nat-sim-smoke.sh` | Direct、relay-only、慢 relay、failover、故障注入仿真回归 | 否 | 本机模拟器端到端回归 |
| `outbound-liveness/live_check.sh` | UDP outbound liveness 检查工具 | 取决于参数 | 解析日志与状态中的 liveness 结果 |
| `release/verify_release_identity.py` | build-info、版本、commit、SHA 校验 | 否 | 发布构建门禁 |
| `staging/validate_staging_config.py` | staging catalog、TLS、audience/region 和 key 校验 | 否 | 默认只读检查 |
| `bootstrap-server.sh` | 新服务器一键远程部署入口 | 否 | 支持原生 systemd 或 Docker，默认安装最新完整 `server-v*` 发布（可用 `--version` 固定） |
| `install-server-docker.sh` | Docker Compose 源码构建与部署向导 | 否 | 自动校验源码包并在容器内构建部署，`--edge-mode nginx` 可自动配置宿主机 80/443；详见[自托管指南](../docs/guides/self-hosting.md) |
| `install-server.sh` | Linux + systemd 安装/无人值守安装脚本 | 否 | 自动安装并初始化配置，保留已有数据库与凭据；详见[自托管指南](../docs/guides/self-hosting.md) |
| `deploy-server.sh` | 将发布包部署至远端服务器并做健康检查 | 是 | SSH/sudo 密码交互读取，加 `--start` 启动并验收 |
| `p2wlan-server` | 服务端本机运维工具（init / setup / check / doctor / backup / restore） | 否 | 日常服务与数据管理入口 |

双机脚本使用示例与字段说明见 `dual-end/mini-air-smoke.md`，服务端安装管理说明见[自托管指南](../docs/guides/self-hosting.md)与[运维指南](../docs/guides/operations.md)。

## 双机脚本的共同安全规则

- 未同时设置 `ALLOW_STAGING_TEST=1` 和 `ALLOW_REMOTE_RESTART=1` 时，真实双机脚本只能 dry-run。
- `REAL_TUN=1` 才能把真实 TUN 业务回包作为生产数据面证据。
- `ALLOW_SHARED_NETWORK=1` 只能用于明确标记的共享网络诊断，不能报告为隔离验收。
- `ALLOW_LEGACY_PLAINTEXT_RELAY=1` 只允许诊断当前 legacy HTTP/TCP 环境，不能报告 TLS relay 通过。
- 密码、token、ticket、私钥和完整 Authorization header 不应出现在命令行日志或 artifact。
- `deploy-server.sh` 不接受 `--password`；省略 `--identity` 时由 SSH 提示登录密码，远端 `sudo` 在 TTY 中提示管理员密码。Actions 只能使用 GitHub Environment 中的 CI 专用 SSH key，不能等待密码输入。
- `PERSIST_PRIVILEGED_SUPERVISOR=1` 只复用本次授权 supervisor；它不是永久系统服务，机器重启或 supervisor 退出后需要重新授权。

## 结果目录

双机脚本应把每次运行写入独立的 `ARTIFACT_ROOT/<run-id>/`，并保存命令、版本身份、git 状态、双端日志、status、timeline、路由、overlay 输出和逐轮指标。重复使用 artifact 目录会被脚本拒绝。

`target/` 下的临时 artifact 不属于发布输入；发布前必须重新生成并通过 release identity gate。
