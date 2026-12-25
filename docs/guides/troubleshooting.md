# 排障指南

排查前建议先记录客户端、daemon、Control 与 Relay 的版本号及发生时间，再按层定位：

| 现象 | 检查要点 |
| --- | --- |
| 无法登录 | 核对 Control 地址、系统时间、HTTPS 证书，先用 `curl` 验证 `/health` 是否正常返回；账号被禁用/封禁时 Control 返回 403 `account_disabled` 或 `account_banned` |
| 登录成功但看不到设备 | 检查房间成员权限与设备审批状态，确认本机 daemon 已正常启动并建好虚拟网卡 |
| 被管理员恢复后仍无法连接或必须重新登录 | 禁用/封禁会撤销旧 JWT、全部设备凭据和 Relay Ticket，恢复不会复活旧凭据；用原密码重新登录，并让客户端重新登记设备凭据/重新取得 Relay Ticket，旧配置不会自动恢复 |
| 管理台看不到禁用/恢复/封禁，或写操作返回 401/404 | 配置独立 `CONTROL_REGISTRATION_ADMIN_TOKEN` 与 `CONTROL_REGISTRATION_ADMIN_NAME`（须与只读 `CONTROL_ADMIN_TOKEN` 不同）并重启 Control；只读令牌不能写账号状态，操作日志通过只读管理令牌查看 |
| 禁用账号后 Relay 仍短时可用或直连仍通 | 检查 Relay 的 `RELAY_REVOCATION_POLL_INTERVAL`、撤权 feed 凭据和 `/readyz`；中继连接在 feed 同步后关闭，feed 不可用或过期时 Relay 拒绝新票据并关闭票据认证连接；已建立的 Direct WireGuard 直连不经过 Control/Relay，不会被服务端主动终止 |
| 启动提示运行目录权限失败 | 查看客户端启动日志与默认运行目录属主，确认旧实例已退出且未使用符号链接 |
| `/health` 正常但 `/status` 返回 401 | 核对诊断 Token 文件读取权限，避免不同配置或实例共用运行/日志目录；刷新状态确认 |
| 只能走 Relay，无法 Direct | 核对双方 NAT 类型、`p2wlan status --json` 中的候选与路径原因码，以及 UDP 防火墙规则 |
| 直连延迟波动大 | 对比异常时间点的 `status --json` 与应用耗时，排查本地发送队列背压、接口 MTU 或设备负载 |
| 仅能通过 Relay 互通，Relay 也连不上 | 核对 Relay TLS 证书、`audience/region`、`/readyz` 状态与吊销 feed 连通性 |
| 看得到虚拟 IP 但应用连不上 | 使用 `p2wlan route verify` 检查本机路由、房间授权状态、目标端口监听及系统防火墙 |
| 重启后状态异常 | 用 `p2wlan status --json` 重新读取当前实例快照，核对网络与会话状态是否已刷新 |
| 本机 `/health` 正常但公网连不上 | 检查域名 DNS 解析是否被 CDN/代理接管、云安全组端口放行及 TLS 证书链 |

## 公网入口与 CDN / 代理端口

如果 `dig +short example.com` 返回 CDN/代理 IP（常见 Cloudflare `104.x`、`172.67.x`），客户端实际连往的是代理而非源站。Cloudflare 默认仅转发常见 HTTP/HTTPS 端口，不会代理 `6667`、`6669`、`18081` 等自定义端口。

建议处理方式：

- **管理面板 / Control**：优先使用 `--edge-mode nginx` 通过 80/443 反代开放，或在 DNS 改为 **DNS only（灰云）** 并放行真实 HTTPS 端口。
- **Relay**：必须使用 **DNS only** 主机名（或支持 TCP/UDP 透明转发的代理），并放行对应 TCP 与 UDP 端口。
- 调整 DNS 后从外部验证可达性：

```bash
dig +short example.com
curl -vk --max-time 10 https://example.com:6667/health
nc -vz example.com 6669
```

- **Control 与 Relay 的证书信任不同**：daemon 的 Control HTTP/WSS 只信任内置公有根证书，不加载系统根或自签 CA；Control 使用自签名/私有 CA 时，即使系统已信任该 CA，daemon 仍会握手失败，通常表现为启动等待并最终超时。Control 入口需使用公网受信任证书。Relay 才加载系统根证书并支持桌面配置 `relay.ca_cert_path`；Windows 开机服务的机器级配置不接受该字段，见 [Windows 远程开机](remote-wake.md)。
- **Windows 启动失败的区分**：`PID_MARKER_FAILED`/“无法确认后台服务的进程身份”是 UAC 提权后 Win32 进程身份校验失败，不是 Control 证书问题；UAC 取消或授权失败属于 UAC 阶段；Control 证书校验失败不会改变进程身份结果，通常表现为 daemon 启动超时。
- 若 Relay 使用自签证书，请让 Relay 客户端信任 `config/relay-ca.crt`（桌面配置路径或系统证书存储）；浏览器提示证书不受信任时先确认是否已完成 CA 配置。不要用自签 Control 证书代替公网受信任的 Control 入口证书。

当宿主机 nginx 已被既有站点占用时，交互安装器会在确认后才接管，不会静默覆盖配置；若需保留原站点，可为 P2WLAN 分配单独子域名（`--edge-mode nginx --panel-domain p2wlan.example.com`），或使用 `--edge-mode external` 手动并入反代规则。

## 常用 CLI 排查命令

```bash
p2wlan --version
p2wlan status --json
p2wlan doctor
p2wlan route verify
p2wlan logs -f
```

- **路径与 MTU 回退**：若直连一段时间后回退至 Relay，可结合 `dplpmtud_probe_send_failed` 与系统接口 MTU 检查是否发生 PMTU 黑洞或本地路由变动；Windows 下如遇驱动/权限启动失败，可同时对照客户端启动日志与 daemon 日志确认具体阶段与错误码。
- **支持日志与密码/权限提示**：图形客户端必须配置服务器地址并登录后才能启动本地网络服务。需要向管理员反馈时，使用支持包生成并按需上传脱敏诊断信息。
