# 网络参考

## 路径与建链原则

P2WLAN 新生成的配置使用 `direct-sticky`（旧配置省略 `path_policy` 时按 `direct-first` 读取，可通过 `path-policy` 调整）：

- 默认在已确认的加密 Relay 可用时承载首包，同时后台探测 LAN、IPv6 与 IPv4 UDP 直连并升级已确认的直连；`direct-first` 保留初始 5 秒直连窗口，`adaptive` 在有待发业务且 Direct 无新进展时可提前使用 Relay。
- 只有在同一网络 generation、对端会话、候选 epoch 下通过 WireGuard 加密验证的直连通道，才会被提升为当前主路径。

## 虚拟 IP 分配

- 默认个人网络（`10.20.0.0/16`）按账号分配。新设备从 `10.20.0.1` 起取该账号的首个空闲地址；不同账号可以复用相同地址，不会因此互通。
- 已登记设备保留原地址，重连或升级时不会重新编号。加入好友房间时使用房间地址，同一房间内的所有设备仍需地址唯一。

## 服务端端口

| 组件 | 默认内部端口 | 公网暴露建议 |
| --- | ---: | --- |
| Control | 18080 | 通过 HTTPS 反向代理开放（须支持 WebSocket Upgrade） |
| Relay TLS | 18081 | 开放给客户端接入（须匹配证书、audience、region 与签名公钥） |
| Relay metrics / readyz | 18082 | 仅限本机回环（`127.0.0.1`）访问 |
| UDP observer | 按需配置 | 可选观测端口，不用于 Relay 数据转发 |

## MTU 与 DPLPMTUD

- Relay 通道默认采用保守的业务分片预算；如果强行配置过高的 Relay MTU（例如 > 1380），可能增加黑洞丢包风险。
- DPLPMTUD 在 Direct 与 Relay 各自独立运行，从保守下限开始探测并在连续成功确认后逐步抬升；检测到连续丢包、退避或网络切换时回退。
- 入口可按路径 MTU 动态调整 IPv4/IPv6 TCP SYN / SYN-ACK 的 MSS，避免大包卡死；传输层支持可选 LZ4 压缩与 FEC 冗余，FEC 恢复密文后重新通过 WireGuard 认证校验。

## UDP Relay

支持 UDP 的 Relay 通过 QUIC DATAGRAM 承载密文数据、可靠流处理注册与心跳。客户端优先尝试 UDP Relay，必要时无缝回退至同一节点上的 TLS Relay；两条传输链路各自独立管理队列与在途报文。

## NAT 分类与 Hard↔Hard 打洞

- **独立观测映射与过滤**：STUN 仅能证明当前出站端口映射稳定，不能等同于陌生入站可达；仅当收到 `CHANGE-REQUEST` 跨源 IP 响应时才确认 `EndpointIndependent` 过滤。
- **主 Socket 与 Socket Pool 分离**：普通 NAT profile 仅基于主 Socket 样本判断分配规律；Socket Pool 为困难 NAT 提供额外并行入口，提升探测命中面。
- **Hard↔Hard 协调打洞（`hh2`）**：双方注册能力满足 `hh2_pair_nomination` 与 `hh2_plan_v2` 时，可协商统一的候选策略（多 Socket 固定锚、单向步长预测或有界生日探测）、共同 `phase` 与起打屏障，并以 250 ms 短窗保护已有在途直连验证避免互相踩踏。
- **有限策略学习**：只根据当前网络与会话内的真实成败结果轻微调整后续策略排序，最多缓存 64 个对端建议并随时间衰减；双端全随机端口 + 严格过滤时仍以 Relay 兜底。

## 探测预算与抗震荡保护

- **分级限速**：前台 UDP 打洞受全局与单目标 IP 速率预算约束（全局默认 512/s、6000/60s，单目标 448/s、4500/60s），避免触发路由器或 CGNAT 连接数风暴；已建立链路的数据收发与保活不消耗此扫描预算。
- **网络切换恢复**：路由接口与网关连续两次变化触发 Socket 重建；Android 8+ / 12+ 基于系统 `NOT_VPN` 物理网络回调与规范化链路摘要触发恢复，同时隔离旧回调句柄，防止过期事件干扰新网络。
- **去重与缓存边界**：Relay 票据缓存最多保留 128 个 `audience/region` 键，过期项与闲置刷新锁按界限清理，所有后台队列和候选通道均设有界超时与容量上限。
