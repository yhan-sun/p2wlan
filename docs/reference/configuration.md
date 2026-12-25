# 配置参考

## Control

| 变量 | 规则 |
| --- | --- |
| CONTROL_BIND / PORT | CONTROL_BIND 优先；内部监听使用 host:port。 |
| DB_PATH | SQLite 文件路径，不是目录；相对路径相对于服务工作目录。 |
| JWT_SECRET | 每个部署独立随机值，持续保存；改变会使现有账号会话失效。 |
| CONTROL_REGISTRATION_MODE | 未设置时默认 `open`，允许公开注册；设为 `approval` 时提交审核申请，设为 `closed` 时拒绝新申请；现有账号仍可登录。显式设置为空或其他值会阻止 Control 启动。 |
| CONTROL_REGISTRATION_ADMIN_TOKEN | 独立管理员写操作 Bearer 令牌，32–256 个字符（建议 `openssl rand -hex 32`），必须与 `CONTROL_ADMIN_TOKEN` 不同。用于管理台注册审批和管理台的账号禁用/恢复/封禁；启用 `approval` 或需要管理台账号写操作时必填；未配置时相关写接口返回 404，界面不显示写入口。 |
| CONTROL_REGISTRATION_ADMIN_NAME | 管理员写操作的审计身份标签（1–32 个字符）；配置写令牌时必填。标签对应令牌，勿多人共用同一身份。 |
| CONTROL_ADMIN_TOKEN | 管理控制台凭据；`p2wlan-config` 默认生成独立 256-bit 随机值。为空时 `/admin` 与 `/admin/*` 返回 404；手工配置时至少 32 个字符，只用于 `/admin/api/v1/*` 的 Bearer 认证，不能复用 JWT_SECRET 或 Relay 凭据。 |
| CONTROL_ADMIN_USERNAME | 可选的管理台登录名，1–64 个 ASCII 字母、数字、点、下划线或短横线，首字符为字母或数字。与密码哈希成对配置。 |
| CONTROL_ADMIN_PASSWORD_HASH | `p2wlan-config --admin-user` 从标准输入读取密码后写入的 bcrypt 哈希，使用无填充 Base64URL 编码。管理台启用时生效。 |
| LOG_UPLOAD_DIR | 支持日志保存目录。托管部署显式配置为服务账户可写的绝对持久路径；默认受管理目录为数据目录下的 `log-uploads`，权限 `0700`。升级保留非空自定义值。 |
| RELAY_CATALOG_JSON | 每项包含唯一 region、audience 和客户端可访问的 tls:// endpoint。 |
| RELAY_TICKET_SIGNER_KEY_FILE / RELAY_TICKET_SIGNER_KID | Control 的 Ed25519 PKCS#8 PEM 签票私钥文件和 key id，必须成对配置；私钥不分发给 Relay。 |
| RELAY_TICKET_SIGNER_JSON | 内联签名配置；生成器使用 `{"active":{"kid":"…","private_key":"…"}}`，其中私钥值为十六进制 seed。与文件方式选择一种；此值按私钥保护。 |
| RELAY_TICKET_TTL | Relay ticket 的短期有效期，默认 5 分钟，允许 30 秒至 15 分钟，不是账号 token 的有效期；Relay 允许 30 秒时钟偏差。 |
| RELAY_REVOCATION_POLL_INTERVAL | Relay 轮询 Control 撤权 feed 的间隔，默认 30 秒（`p2wlan-config` 生成的部署默认 5 秒），必须大于 0。feed 不可用或超过 `3 × 间隔 + 10 秒` 未成功同步时，Relay readiness 失败、拒绝新票据认证并关闭票据认证的中继连接。 |
| RELAY_REVOCATION_FEED_TOKEN | Control 与 Relay 之间独立的撤权凭据。 |

原生部署和 Docker Compose 均从私有 `control.env` 读取 `CONTROL_REGISTRATION_MODE`。修改后，原生部署重启 Control，Docker Compose 重新创建 Control 容器以重新读取环境变量。关闭注册后，`POST /api/v1/register` 返回 HTTP 403 与 `registration_closed`；不会停用现有账号、撤销已签发凭据或受理审批申请。

审批模式下，使用支持审批的 Flutter 客户端或 CLI 注册。HTTP 202 返回申请编号和一次显示的审批码，不发放登录凭据。容量为 100 个待审申请，申请 7 天过期。申请人通过可信渠道向管理员提供编号和审批码，管理员确认身份后在管理台「账号」页使用独立写令牌批准或拒绝。批准后用原有账号密码登录；服务不会发送验证邮件。管理台显示最近 100 条审批结果和操作日志，数据库保留最近 10,000 条，不包含邮箱、密码或审批码。写令牌仍配置时，可处理切换模式前提交的申请。若申请人遗失审批码，管理员可拒绝该申请，申请人再重新提交。

### 账号状态与撤销行为

- 管理台账号列表和详情显示账号状态：`active`（正常）、`disabled`（已禁用）、`banned`（已封禁）。禁用、恢复和封禁通过 `POST /admin/api/v1/accounts/{id}/status`（动作 `disable`、`restore`、`ban`）执行，只接受独立写令牌；只读管理令牌不能写账号状态。成功返回新状态与撤销设备/凭据计数，不返回凭据内容。重复或不允许的状态转换返回 409，动作无效返回 400，账号不存在返回 404。数据库写入或事务失败返回 503 且整次操作回滚，不改变状态、凭据、Relay 撤权或审计记录；未配置写令牌时接口返回 404。
- 状态机：正常→禁用、正常/禁用→封禁、禁用/封禁→正常。每次转换递增账号的 `auth_epoch`。禁用或封禁在同一事务内：撤销该账号**所有设备的所有设备凭据**、为这些凭据写入 Relay 凭据撤权记录、为已记录签发的 Relay Ticket 写入 JTI 撤权记录、清除设备在线与 endpoint、写入脱敏操作审计；事务提交后关闭该账号设备的 Control WebSocket。恢复只把状态设回正常并再次递增 `auth_epoch`，不会恢复旧设备凭据、旧 JWT 或 Relay 撤权记录，也不会清除已签发 Ticket 的 JTI 撤权。恢复后用户可用原密码重新登录，但必须重新取得设备凭据和 Relay Ticket；旧登录令牌、旧设备凭据和旧 Ticket 不会重新生效。设备凭据登记在事务内校验账号仍为 `active`，与禁用/封禁并发时只能整体先于撤权提交或被拒绝，不会留下未撤销的新凭据。
- Control 的每次请求都校验账号状态与 JWT 中的 `auth_epoch`；禁用或封禁后的下一次 Control HTTP/WebSocket 鉴权即被拒绝，已进入处理中的请求不会中途取消。WebSocket 升级后、加入信令 Hub 前会在按设备的会话围栏内再次校验凭据、账号状态和设备权限；已鉴权但尚未登记的连接若与禁用/封禁交错，登记前校验失败并关闭，不会成为有效会话，也不能替换或中断恢复后建立的新会话。事务提交后的断连只关闭仍持有本次被撤销凭据的会话，延迟到达的旧断连回调不会误断恢复后的新会话。若 Control 读取账号存储失败，则按 fail-closed 返回 503，不把无法校验的令牌放行。Relay 通过独立撤权 feed 获取凭据与 JTI 记录，按 `RELAY_REVOCATION_POLL_INTERVAL` 同步；同步后拒绝已撤销 Ticket，并关闭使用已撤销凭据或 JTI 的既有中继连接。feed 不可用或过期时 Relay readiness 失败、拒绝新票据认证并关闭票据认证的中继连接。
- Relay Ticket 由 Control 签发时记录 JTI 与账号/设备/凭据归属，数据库保留 24 小时撤权记录；`RELAY_TICKET_TTL` 默认 5 分钟、最长 15 分钟。升级前未记录 JTI 的极旧票据不在按票据记录撤销的范围内；不带 `credential_id` 的旧版票据仍遵守 Relay 现有兼容规则，只在其设备或 JTI 被单独撤销时拒绝，最长在票据 TTL 内自然过期。
- 已建立且不经过 Control/Relay 的 Direct WireGuard 对等会话不由 Control 主动终止；账号禁用/封禁会切断 Control 会话并让 Relay 中继连接在 feed 同步后失效，但不能远程清除设备间已有的直连加密会话。需要立即终止这类设备间业务时，应同时停止对应客户端/daemon 或断开其网络。
- 升级迁移自动为 `users` 增加 `status`（默认 `active`）和 `auth_epoch`（默认 0），并创建操作日志与已签发 Relay Ticket 记录表；既有正常账号可继续登录。升级前签发且未携带 `auth_epoch` 的用户 JWT 按 epoch 0 兼容，在账号首次状态转换前仍有效；账号首次禁用/恢复/封禁后，这类旧令牌和旧 epoch 令牌都会被拒绝。旧审批决定会回填到统一操作日志。备份和恢复保留账号状态、epoch、撤权记录和日志；回滚到不识别新列的旧版本前必须恢复升级前数据库快照。

未配置或留空 `LOG_UPLOAD_DIR` 时，Control 在 `DB_PATH` 为绝对路径的情况下使用数据库父目录下的 `log-uploads`；`DB_PATH` 缺失或为相对路径时，兼容默认仍为进程工作目录下的 `data/log-uploads`。固定归档的 manager 使用显式绝对路径，避免旧服务缺少工作目录配置时把支持包存到其他位置。该回退不接管不可写目录，也不改变已配置的日志路径。

`CONTROL_ADMIN_TOKEN` 用于开启同一 Control 地址下的运维管理台的只读访问及只读 Admin API（如 `/admin/api/v1/connections`、`/admin/api/v1/audit` 等）；生产公网环境建议配合 HTTPS 反向代理启用。`p2wlan-config` 与 `p2wlan-server init` 默认会为新部署生成独立的随机只读管理令牌并写入受保护的 `control.env`；早期升级而来的部署也可通过 `p2wlan-server setup` 自动补齐。审批和账号状态写操作还需要独立的 `CONTROL_REGISTRATION_ADMIN_TOKEN` 与 `CONTROL_REGISTRATION_ADMIN_NAME`。不使用管理台时，清空只读管理令牌与写令牌并重启 Control 即可关闭管理台。

Control 信令服务在 WebSocket `ready` 帧中向客户端声明 `path_telemetry_v1` 能力；客户端同样支持该能力时，启用基于信令长连接的路径遥测通道（并在不可用时自动降级为 HTTP POST `/api/v1/telemetry/paths`）。


## Relay

| 变量 | 规则 |
| --- | --- |
| RELAY_BIND | Relay TCP/TLS 数据入口。 |
| RELAY_UDP_BIND | 可选的 QUIC DATAGRAM 监听地址。留空时只监听 TCP/TLS。启用时需要 TLS、票据认证和关闭匿名注册。 |
| RELAY_TLS_CERT / RELAY_TLS_KEY | 匹配的完整证书链和私钥。 |
| RELAY_TICKET_KEYRING_JSON | 非空 JSON 对象，形如 `{"key-id":"<64 位十六进制 Ed25519 公钥>"}`；key id 和公钥必须对应 Control 的签名配置，不填写私钥、JWT_SECRET 或 TLS 证书。 |
| RELAY_AUDIENCE / RELAY_REGION | 必须与 Control catalog 的一项完全匹配。 |
| RELAY_REVOCATION_FEED_URL | 分机部署使用 HTTPS；同机可用受保护的 loopback 路径。 |
| RELAY_REVOCATION_FEED_TOKEN | 必须与 Control 完全相同，但不能复用 JWT_SECRET。 |
| RELAY_METRICS_BIND | 只绑定 127.0.0.1 或 IPv6 loopback。 |
| RELAY_REQUIRE_AUTH | 生产保持 true。 |
| RELAY_ALLOW_LEGACY_UNAUTH | 生产保持 false。 |
| RELAY_ALLOW_INSECURE_PLAINTEXT | 生产禁止。 |

配置生成器会检查目录、证书、签票关系和随机秘密。正式启动还必须拒绝占位符、弱默认值和缺失证书。

`p2wlan-config --print-relay-keyring` 读取现有 `RELAY_TICKET_SIGNER_*` 环境配置，仅输出对应的公钥 JSON，不生成或替换密钥；它不能与配置生成参数或位置参数同时使用，失败时不会输出部分 JSON 或创建配置目录。全新同机安装和已有配置恢复步骤见[自托管指南](../guides/self-hosting.md#relay-配置缺失时恢复)。Relay 配置缺失时须补齐配置，保持认证与 TLS 启用。

## 客户端传输配置

配置文件的 `transport` 段可省略，旧配置按以下默认值读取。通过 `p2wlan config set` 修改后重启对应客户端。

Windows、macOS 和 Linux 桌面客户端可在「设置 → 高级网络 → 传输策略覆盖」分别设置 FEC、压缩和 QoS。默认使用配置文件中的值，不覆盖原有 CLI 设置。显式选择是仅在启动本机网络时传给 daemon 的运行时覆盖；配置文件仍保留原值。已运行的个人网络及房间网络需要分别重新连接才会使用新设置。选择「使用配置文件」并重新连接即可恢复本机 profile 的原值。强 FEC 需要额外带宽；高码率串流排障时建议每次只调整一项，对比实际吞吐、丢包与排队时间，再决定是否保留。

| 字段 | 默认值 | CLI 键 | 说明 |
| --- | --- | --- | --- |
| `mtu_mode` | `"auto"` | `mtu-mode` | `auto` 沿用 `network.mtu` 作为 TUN 上限。整数 576–65503 指定 TUN 上限。实际 Direct UDP 尺寸仍受已确认的路径 MTU 限制。 |
| `enable_mss_clamping` | `true` | `mss-clamping` | 读取 TUN 后钳制合格 TCP SYN 和 SYN-ACK 的 MSS。 |
| `fec_mode` | `"auto"` | `fec-mode` | `auto` 按对端反馈的丢包情况选择冗余。若本地发送积压，或同一直连路径同时出现高丢包和最新实测往返时延明显升高，会短暂停止新增可选纠错；仅丢包不会触发这项保护。`light` 和 `strong` 固定发送档位，`off` 关闭冗余。需对端支持。 |
| `compression` | `"auto"` | `compression` | 只对协商成功且收益足够的报文使用 LZ4。`off` 关闭本端发送压缩。 |
| `enable_qos` | `true` | `qos` | 控制、交互和吞吐流量使用有界加权队列。纠错冗余独立调度，不会在队列满时驱逐未发送的原始业务包。 |
| `max_tx_mbps` | 未设置 | `max-tx-mbps` | 使用正整数限制数据面发送速率，或用 `off` 清除。 |
| `relay_transport` | `"auto_udp_first"` | `relay-transport` | Relay 候选优先尝试认证 UDP。选择 `tls_only` 时只使用 TLS。 |

`p2wlan doctor` 显示已加载的配置和运行指标。`p2wlan status --json` 的 `transport` 对象包含 MSS 钳制、FEC 恢复、压缩节省、QoS 丢弃、防重放拒绝和当前 Relay 模式。其 `peers` 列表包含当前路径 MTU、RTT、最小 RTT、抖动、接收丢包估计、发送 FEC 档位和采样吞吐。Auto 的发送档位为 `congestion_suppressed` 时代表根据近期本地原包队列积压暂停生成冗余，并非永久关闭。首次读取吞吐需要建立采样基线，RTT 和 Relay 模式在未获得证据时为空。

`transport.fec_auto_suppressed_originals` 统计已经发送的原包中、远端反馈要求 Auto 冗余但因本地积压暂停编码的包数；`local_original_queue_drops` 和 `local_parity_queue_drops` 分别统计本地发送队列中因容量或排队超时丢弃的 TUN 原包和纠错冗余记录，不是公网丢包率。新字段 `local_original_queue_drop_breakdown` 按容量不足（`capacity`）和排队超时（`expiry`）、TCP/UDP/其他或无法解析、控制/交互/吞吐类共 18 个固定计数，仅统计上述本地原包丢弃；类别根据原始包判断，不代表关闭 QoS 时的实际队列调度顺序。分片、受保护和无法解析的传输头归入 `other_or_unparsed`，不保留地址、端口、数据内容或流标识。计数在并发采样中可能短暂不同步。接收序列缺口覆盖同一认证 WireGuard 会话中的业务、冗余和反馈记录，无法单凭未收到的 counter 判断丢失的记录种类；分配 counter 前的本地队列驱逐不产生这类缺口。

客户端的 `relay.allow_insecure_plaintext` 默认是 `false`。HTTP Control 或服务端下发的明文 Relay 地址不会自动开启它。隔离开发测试可在本地配置中显式设为 `true`，也可以向 daemon 传入 `--allow-insecure-plaintext-relay`。公网部署保持关闭。

## 对端身份与本地私钥

在指定 profile 的 `network` 下设置 `peer_trust` 可启用严格对端验证。以下为示例字段，需替换为独立核验后的设备数据：

```json
{
  "peer_trust": {
    "mode": "strict",
    "network_id": "example-network",
    "peers": [{
      "node_id": "node-example",
      "public_key": "119923bc9a827521e55af245bd2a27f7fa339675fd7135e93ec39c535f00d6b3",
      "virtual_ip": "10.20.0.2"
    }]
  }
}
```

名单最多包含 1024 台设备，网络 ID 必须与该 profile 一致。空的严格名单会拒绝所有对端。默认 `control` 模式按 Control 提供的身份映射工作。对端管理员可在自己的设备上通过 `p2wlan config show` 读取 `device-public-key`，通过 `p2wlan status --json` 读取注册后的 `node_id` 和 `virtual_ip`，然后经独立可信渠道确认这些值。更换设备、公钥或虚拟地址时，停止该 profile，核对新字段，更新条目后再启动。设备私钥封装的操作见[客户端指南](../guides/client.md#保护本地设备私钥)。

## 客户端资源观测

客户端软件缓冲观测由 `diagnostics.resource_capture` 控制，缺省为 `false`。只有它与 `diagnostics.enabled` 同为 `true` 时，daemon 才为本次进程建立观测。CLI 可设置并保存：

    p2wlan config set resource-capture true

该命令同时启用本地诊断；重新启动对应 daemon 后生效。读取使用 `p2wlan status --resources`，经原有实例诊断令牌访问 `GET /resources`。关闭使用 `p2wlan config set resource-capture false` 后重启，不会关闭其他诊断。资源观测的单位、不可用状态和覆盖限制见[路径可观测性](path-observability.md#软件缓冲资源观测)。

## 远程开机

| 配置 | 生效条件 |
| --- | --- |
| `wake.proxy` | 默认 `false`。设为 `true` 后，兼容的桌面或 OpenWrt daemon 使用设备凭据登记代理能力，并轮询当前注册所属网络的任务。 |
| `wake.proxy_interface` | 可选。限定发送魔术包使用的本地接口，例如 `br-lan`。未配置时使用符合条件的局域网接口。 |
| `wake.allow_remote` | 默认 `false`。设为 `true` 后，Windows daemon 使用设备凭据登记可用的有线网卡 MAC。关闭后，daemon 连到 Control 时撤销登记。 |

修改后重启对应 daemon。使用 `p2wlan wake proxy on` 启用代理，使用 `p2wlan config set wake-allow-remote true` 启用目标登记。代理限流按 daemon 进程计算，每分钟最多八个发包任务，对同一 MAC 至少间隔五秒。Control 另外限制每个网络和目标的活跃任务数量。Windows 服务使用 `%ProgramData%\p2wlan\` 下的机器级配置，且不接受 `relay.ca_cert_path`；Control 的 HTTPS/WSS 也只信任内置公有根证书。配置权限、硬件准备和 LAN 测试见 [Windows 远程开机](../guides/remote-wake.md)，证书信任差异见[安全模型](../explanation/security-model.md)。

## 客户端路径策略

`network.business_padding_16` 默认关闭。开启后，满足条件的 IPv4 和 IPv6 业务报文在加密前最多补 15 字节，长度向上对齐至 16 字节。Direct（含局域网直连）只在有当前业务 MTU 预算时填充，Relay 填充后的内部 IP 报文最多为 1168 字节。原包可发送而填充超预算时，仍按原长发送。保活、控制及 MTU 探针继续使用原长度。

    p2wlan config set business-padding-16 true

重启对应 profile 后生效。填充降低长度精度，端点、时序及包量仍可观察。

内核按大小拒绝已填充的 Direct 报文时，客户端会撤销对应的 MTU 预算，并保留一轮以原长发送的机会。重试仍受原发送期限约束，且需要当前 Direct 预算或已就绪的 Relay 路径。

新生成的配置使用 `relay.path_policy=direct-sticky`。对端确认加密 Relay 后即可承载首包。双方协商紧凑探测时，同一 UDP 地址和本地 socket 须连续返回两个独立挑战，随后由 WireGuard 验证直连。已确认的健康 Direct 保持优先，失活后可回到已确认的 Relay。

旧配置省略 `path_policy` 时仍按 `direct-first` 读取，所有显式保存的策略继续生效。要为首次在线 peer 保留 5 秒直连窗口，可运行以下命令后重启 daemon。

    p2wlan config set path-policy direct-first

`auto` 允许立即 Relay 回退，`score` 比较已确认路径质量，`relay-only` 只使用 Relay 业务路径。`prefer_direct=false` 同样只允许 Relay。

Relay-only 启动时不解析 Direct 专用的 STUN 或 UDP observer 地址，也不启动 Direct 探测和 UDP 连接任务；Control、Relay 与 WireGuard 会话维护仍正常运行。其他路径策略保留 Direct 升级能力。

`relay_startup_timeout_ms` 仍默认为 3000，旧字段 `fallback_timeout_ms` 仍是读取别名。在 Direct-first 下，首次业务 FIFO 的总等待预算包含 5 秒直连窗口，再加配置的 Relay 启动等待；未配置 Relay 时只等待 Direct，不会虚构中继。该预算不会因每个新业务包或候选刷新而无限续期；队列仍受原有包数、字节数和 generation 边界保护。

CLI 的 `--prefer-direct` 与 `relay-policy=direct` 选择 Direct-first；显式 `--prefer-relay` 或 `relay-policy=prefer-relay` 使用兼容 Auto，不等同于 Relay-only。

### 对端协商的 UDP 探测

这些字段位于客户端配置的 `network` 对象中。也可用短横线形式通过 CLI 设置，例如 `p2wlan config set max-punch-pps 80`。两端通过带版本和期限的候选信令交换 NAT 画像，旧客户端继续使用原有候选协议。网关已映射地址优先；随机映射保留最近一次有效观察的端口。每轮 20 秒，整个尝试最长 120 秒；候选、身份或网络失效会提前结束。发包使用协商的具体地址，也可反向确认发布过的 IP 上收到的认证请求来源。

| 配置项 | 默认值 | 作用 |
| --- | --- | --- |
| `disable_sym_hole_punching` | `false` | 开启后跳过双方均为对称映射的协商探测。 |
| `lazy_p2p` | `false` | 等到 peer 有业务流量后才启动协商探测。 |
| `max_punch_pps` | `200` | 紧凑探测包每秒上限，封顶 200；设为 0 可停用。 |
| `max_punch_sockets` | `24` | 限制同一 UDP 传输上用于协商探测的 socket 总数，主 socket 占一个名额，硬上限为 30。设为 0 或 1 时只使用主 socket。 |
| `linear_scan_count` | `50` | 首次按步长排序时最多尝试的已发布候选数。 |
| `firewall_probe_addresses` | `[]` | 配置具有 STUN Binding 服务的固定 IP 和端口。与已配置的 UDP observer、STUN 服务器合计最多使用 8 个地址。 |

双方都是线性对称映射时，首轮发包 5 秒后可用一个临时本地端口重试对端已发布的 IPv4 地址。该端口连续收到两个不同挑战的有效应答后才能交给常规直连验证。轮次切换、取消或超时会关闭尚未晋升的临时端口。

网关授权 PCP 或 NAT-PMP 映射时，客户端以网关返回的租期计算续租时间。同一网关上的 PCP 映射续租会沿用原映射的 nonce，并建议网关继续分配上次返回的公网地址和端口。[PCP MAP 续租规范](https://www.rfc-editor.org/rfc/rfc6887.html#section-11.2.1)

`p2wlan doctor` 显示两端 NAT 画像、队列长度、近期实际发包量及路径成本。UDP 可达性为 `unknown`、`available` 或 `blocked`。同一网络上的对端共享观察结果。观察点探测判为阻断时记录 `UDP_BLOCKED`，业务可继续使用已确认的 TLS Relay。业务唤醒后的下一次检查会先访问配置的 STUN 观察点，收到有效回应后才恢复向对端发送 UDP 探测。没有配置观察点时保留 `unknown`。

### 双方配置的 TCP 直连

客户端配置的 `network.tcp_direct` 默认省略。两端各自配置 `listen` 为本机接口地址和 TCP 端口，并在 `peers` 对象中填入对端的节点 ID 与允许连接的完整 TCP 地址。若网关已经为监听器配置端口转发，`advertise` 可填写对应的外部地址。每个客户端最多配置 32 个对端，网络需要允许该 TCP 连接。

监听成功后，节点只向已配置的对端发布地址。节点 ID 字典序较小的一端发起连接。两端核对信令候选、会话身份并完成两轮认证后，路径可承载 WireGuard 业务。诊断字段 `active_path_type` 为 `tcp_direct`，成本为 4。链路关闭、会话更换、候选撤回或过期时，已确认的 Relay 可以接续业务。`relay-only` 禁用 TCP 直连。

双方可在 `network.tcp_direct` 中启用 `simultaneous_open`（默认 `false`）。在支持端口复用的平台，两端通过已认证的 TCP 连接交换就绪状态、测量往返时间，再各从自己的监听端口连接已配置的对端地址。两端都在新连接完成认证并确认结果后，业务才使用该连接。若系统不支持共享端口，或本次同时打开未成功，业务仍可使用已认证的普通 TCP 连接。这项功能要求双方配置的 TCP 端点可达。TCP 承载业务期间，`p2wlan doctor` 的 `tcp_open_method` 显示实际建连方式，取值为 `simultaneous` 或 `dial_listen`。[TCP 同时打开规范](https://www.rfc-editor.org/rfc/rfc9293.html#section-3.5)

### 网络实验开关

| 配置 | 生效条件 |
| --- | --- |
| `network.early_candidate_signaling` | 默认关闭。开启后，已绑定 socket 的全局 IPv6 Host 或首个有效公网 STUN 映射可进入首轮信令。后续发送完整候选集。接收端仅对同一身份、同一进程代际且保留全部原地址和来源的增量延续检查。 |
| `relay.path_policy=adaptive` | 用 `p2wlan config set path-policy adaptive` 设置。已存在待发业务、当前 Relay 写入者在线并完成对端确认，且 Direct 至少 750 ms 没有新的成功进展时，可提前承载首包。正在加密验证的 Direct 保留原始窗口，后台仍可升级直连。 |
| `network.accelerated_consent` | 默认关闭。选中的同一路径连续两次未回复保活时，可追加一次有独立 nonce 和超时的验证。第三次真实失约才触发降级。在同一会话和本地 socket 上，已认证业务的来源端口发生变化时，可继续使用原直连，同时对新端口发起加密验证。只有原路径、会话、本地 socket、验证所有者和请求编号仍匹配，才切换业务。同 IP 上的应答端口可以与请求端口不同，但新应答来源必须已独立验证。来源端口变化触发的验证对每个对端最多每 8 秒发起一次。冷却期内多次换端口时，仅保留最近的已认证来源，冷却结束后须从该端口再次收到已认证流量才能发起验证。稳定的非对称收发端口不会重复触发。 |
| `relay.warm_failover` | 默认关闭。配置多个认证中继时，主连接断开后可接管另一条仍持有有效票据的已注册连接。备用中继承载业务前，双方须在新连接完成加密确认。 |
| `RELAY_UDP_OBSERVER_ALTERNATE_BIND` | Relay 管理员可搭配 `RELAY_UDP_OBSERVER_BIND` 绑定同族、异 IP 和异端口的本机地址。客户端对主地址发送 CHANGE-REQUEST，备用地址回包。目录项设置 `udp_observer_change_ip=true` 并填写 `udp_observer_endpoint` 后，客户端优先尝试该观察点。 |

本地诊断中的 `failure_kind` 区分 STUN 观察点超时、本机 I/O 失败、无效回复、缺少映射和地址族错误。仅观察点失联时，NAT 画像保留 `unknown`。两条路径均已验通时，`quality_policy_preview` 提供现有 Score 策略在该次快照中的选路和原因。Linux 和 macOS 的桌面路由监测还会在系统睡眠至少两秒后重新验证连接。
