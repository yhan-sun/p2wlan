# OpenWrt 路由器节点

OpenWrt 包包含 CLI、daemon、procd 服务和 sysupgrade 配置保留规则。它让路由器本机加入 P2WLAN。默认不发布 LAN 子网、不修改 WAN 防火墙，也不启用 LAN 转发。需要图形界面的用户仍使用桌面客户端，当前没有 LuCI 插件。

## 兼容范围

| OpenWrt | 包格式 | 包架构 |
| --- | --- | --- |
| 24.10 | `.ipk` / opkg | `x86_64`、`aarch64_generic`、`aarch64_cortex-a53`、`aarch64_cortex-a72`、`aarch64_cortex-a76` |
| 25.12 | `.apk` / apk | 同上 |

二进制使用静态 musl 和基础 CPU 指令集。ARM64 的多个包使用相同指令集，分别标注固件认可的包架构，不能用 `all` 或强制忽略架构来安装。32 位 ARM、32 位 x86、MIPS、厂商私有固件和 snapshot 不在当前包范围内。普通 Linux 的 glibc tarball 不能用于 OpenWrt。

原生依赖为 `kmod-tun`、`ip-full`、`jsonfilter`。`kmod-tun` 必须来自与正在运行的内核匹配的固件软件源；缺少匹配模块时应修复固件/软件源，不能强制忽略内核依赖。安装前检查闪存空间，下载和解包还会使用 `/tmp` 内存；不要在存储不足的设备上安装。

## 安装和连接

在路由器上以 root 运行，使用一个明确且包含 OpenWrt 资产的版本。将示例控制台地址和账号替换为实际值：

```sh
VERSION=v0.1.170
wget -O /tmp/p2wlan-install.sh "https://raw.githubusercontent.com/yhan-sun/p2wlan/$VERSION/scripts/install-openwrt.sh"
sh /tmp/p2wlan-install.sh --version "$VERSION"

p2wlan config set control https://control.example.com
p2wlan login -u user@example.com
p2wlan up
p2wlan status
p2wlan room list
```

安装器读取固件版本和 `DISTRIB_ARCH`，从同一 tag 下载原生包与 `RELEASE-MANIFEST.json`，验证包的 SHA-256 后交给 apk/opkg 安装依赖。25.12 使用 `--allow-untrusted` 安装项目提供的本地 APK；项目包未使用 OpenWrt 官方签名密钥，下载完整性由固定 tag 的公开 manifest 校验。HTTPS 下载需要设备时间正确且具备 CA 证书。只查看选择结果可加 `--dry-run`。

首次安装不会生成共享设备身份，也不会在未配置或未登录时反复启动。登录后可按[房间指南](rooms.md)加入房间。配置、设备密钥和登录凭据保存在 `/etc/p2wlan/p2wlan-config.json`，目录权限 `0700`、文件权限 `0600`。不要把这份配置复制给另一台设备。

## 服务和升级

```sh
p2wlan down
p2wlan up
/etc/init.d/p2wlan enable
/etc/init.d/p2wlan disable
p2wlan logs
logread -e p2wlan
```

默认个人网络配置的 `up/down` 由 procd 管理。`room connect` 创建的独立房间实例仍由 CLI 管理，重启路由器后需重新连接。停止会同时移除 procd 的自动重启状态；重复 `up` 复用同一进程。启动失败时检查日志，CLI 不会另起一个绕过 procd 的 daemon。服务崩溃后最多进行五次快速重启，持续失败会停止重试。`enable/disable` 控制开机启动；`/etc/config/p2wlan` 的 `main.enabled` 可禁用服务启动。

日志和诊断令牌位于 `/var/run/p2wlan`，重启后清空；daemon 的文件日志有轮转上限。系统服务启用 loopback 诊断接口供 CLI 查询状态，端口沿用配置中的 `diagnostics.bind`。`--config` 指向其他配置时仍使用独立 CLI 实例，不归默认 procd 服务管理。系统服务固定使用默认配置和状态目录，环境变量不能把它的诊断状态重定向到另一个实例。

升级时先 `p2wlan down`，将上面的 `VERSION` 改为目标版本并重新运行原生安装器，再 `p2wlan up`。`p2wlan update` 会拒绝在 musl/OpenWrt 上安装普通 Linux 的 glibc 包。JSON 配置不随包覆盖，UCI 配置属于包管理器的 conffile；`/lib/upgrade/keep.d/p2wlan` 保留 `/etc/p2wlan/`。跨固件升级仍需自行备份配置，并确认新固件属于兼容范围。

TUN 设备由 daemon 创建并分配地址；不要同时让 netifd 为同一设备分配地址或删除路由。需要通过虚拟网访问路由器上的业务端口时，应为自己的防火墙配置添加最小范围的接口和端口规则。此包不自动开放管理端口。需要同账号远程访问时，可按下文显式配置子网网关。

默认防火墙可能拒绝未归属 zone 的 TUN 入站流量。需要允许其他节点 ping 路由器时，可按现有配置在 `/etc/config/firewall` 中合并下面的独立 zone 和 IPv4 ICMP 规则。默认个人网络接口为 `p2wlan0`，房间接口为 `p2r` 加房间 profile 摘要；`p2r+` 匹配这些房间接口。自定义接口名时应相应修改 `device`；已有同名 zone 时先合并规则，避免重复定义。语法见 [OpenWrt 防火墙配置](https://openwrt.org/docs/guide-user/firewall/firewall_configuration)。

```text
config zone 'p2wlan'
        option name 'p2wlan'
        list device 'p2wlan0'
        list device 'p2r+'
        option input 'REJECT'
        option output 'ACCEPT'
        option forward 'REJECT'

config rule 'p2wlan_ping'
        option name 'Allow-P2WLAN-Ping'
        option src 'p2wlan'
        option family 'ipv4'
        option proto 'icmp'
        list icmp_type 'echo-request'
        option target 'ACCEPT'
```

用 `fw4 check` 检查后运行 `/etc/init.d/firewall reload` 应用。这条规则只允许虚拟网络上的 IPv4 ping；业务 TCP/UDP 端口需单独添加以 `p2wlan` 为来源 zone 的规则，按需限定来源虚拟 IP 和目标端口。不要把 WAN 或 LAN 接口加入这个 zone。

## 从源码构建

在 Linux x86_64 主机上安装 Rust、对应 musl target，以及 workflow 中列出的 SDK/QEMU 依赖，然后在干净且已提交的 checkout 中运行：

```sh
rustup target add aarch64-unknown-linux-musl x86_64-unknown-linux-musl
python3 scripts/openwrt/build.py --series 25.12 --arch arm64 --tag v0.1.170 --work-dir /tmp/p2wlan-openwrt --output dist-release
```

`--series` 可为 `24.10` 或 `25.12`，`--arch` 可为 `arm64` 或 `x64`，tag 必须与当前源码版本一致。构建器会校验 `scripts/openwrt/targets.json` 中固定的官方 SDK、内核与 rootfs 摘要，使用静态 musl 工具链编译并打包，并在对应内核的 QEMU 环境中完成安装与 TUN/procd 验证。


## 个人网络子网网关（Linux / OpenWrt）

子网网关让同账号的 Linux 客户端用远端设备原有的局域网 IPv4 地址访问它。目标设备不用安装 P2WLAN。首版只接受一个 RFC1918 前缀，可使用单设备的 `/32`；不支持好友房间、出口节点、IPv6 或网段重叠。不复制广播，也不桥接局域网。

先让网关与访问端正常登录同一账号的默认个人网络，并使用支持子网租约的 Control（生产环境使用 HTTPS）。记录网关的设备 ID（诊断状态中的 `node_id`，不是它的虚拟 IP）。停止两端 daemon 之后，在各自 daemon JSON 配置的现有 `network` 对象内加入 `subnet` 键。例如，网关侧：

```json
{"subnet":{"role":"gateway","prefix":"192.168.50.0/24","lan_interface":"br-lan"}}
```

访问端使用相同前缀，并指定该网关的设备 ID：

```json
{"subnet":{"role":"client","prefix":"192.168.50.0/24","gateway_device_id":"替换为网关设备 ID"}}
```

- 网关需要可用的 `ip`（支持 JSON 路由查询）与 `nft`、现有 IPv4 转发权限，以及指向该前缀的直连 LAN 接口。P2WLAN 不修改全局转发开关或替换 OpenWrt 的 fw4 规则；管理员应在已有防火墙中只准许所需的 TUN→LAN 转发及已建立连接的回包。
- 子网流量在网关出 LAN 前使用源地址转换，目标设备看到的是网关的 LAN 地址。此功能不开放网关本机的 LAN 管理入口。
- 重新启动两端后，查看「故障排查 → 高级」的子网状态。路由和租约均有效才显示启用；看不到网关、租约过期或网络重叠时不要把流量当作可达。
- 要禁用，停止 daemon，删除 `network.subnet` 再启动。访问端遇到临时租约丢失时，已安装的专用 TUN 路由可以短时继续拦住目标流量，授权失效的报文会被丢弃。
