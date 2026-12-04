# 飞牛 fnOS 上自托管 P2WLAN

本页用于在飞牛 NAS 上部署 **Control + Relay 服务端**。使用飞牛提供的 Docker 和 P2WLAN 的正式服务端发布包，不安装 systemd unit，不让安装器接管飞牛的网页入口。它不把 NAS 变成 P2WLAN 客户端，不启用 TUN 或 LAN 子网转发，也不是飞牛应用中心的 FPK 安装包。当前未在真实 fnOS 设备完成安装、重启和升级验证。

## 准备

- 在飞牛应用中心安装并启动 Docker。在 NAS 同一台主机上确认 `docker info` 和 `docker compose version` 可用。P2WLAN 需要本地 rootful Linux Docker，不能使用远程 context、rootless 或用户命名空间映射；Compose 应支持 `up --wait`。
- 先按[飞牛存储空间指南](https://help.fnnas.com/articles/v1/volume/create)确认已挂载的存储空间。部署目录应位于该数据盘，使用独立的管理员目录，不放进公开文件共享。
- 准备 Relay 的域名和受客户端信任的 TLS 证书；把 HTTPS/WSS 入口交给已有反向代理。不要占用飞牛正在使用的 80/443，也不要直接暴露 Control 的内部 HTTP 端口。

## 部署

在 NAS 上下载仓库中的 [存储卷检查脚本](../../deploy/fnos/check-volume.py)，或从仓库根目录运行。用实际数据卷挂载点替换示例；脚本不创建目录，不启动容器。只有检查通过才继续，避免卷未挂载时误把数据库写到系统盘：

```bash
volume=/vol1
deployment="$(python3 deploy/fnos/check-volume.py "$volume")" || exit 1
printf '%s\n' "$deployment"
```

选择确实带有 Docker 源码资产的正式 `server-vX.Y.Z`，用实际版本、域名和证书路径替换示例：

```bash
curl -fsSLo bootstrap-server.sh https://raw.githubusercontent.com/yhan-sun/p2wlan/main/scripts/bootstrap-server.sh
sudo bash bootstrap-server.sh --method docker --docker-mode build --edge-mode external \
  --version server-vX.Y.Z --non-interactive --dir "$deployment" \
  --relay-endpoint tls://relay.example.com:18081 \
  --tls-mode files --tls-cert /path/to/fullchain.pem --tls-key /path/to/privkey.pem
```

不要传 `--install-deps`。如果已有 Docker 不满足条件，先在飞牛界面维护 Docker，而不是用 P2WLAN 替换 NAS 系统组件。此方式会核验同一发布的源码资产再构建容器，生成匹配的 Control/Relay 凭据；不会启用内置 edge，不修改宿主机 nginx。

## 检查与维护

1. 在部署目录执行 `sudo docker compose ps`，确认 Control、Relay 进入健康状态。若未健康，执行 `sudo docker compose logs --tail 100 control relay`，分享日志前脱敏。
2. 按[自托管指南的外部反向代理模式](self-hosting.md#复用现有-nginx反向代理)配置 HTTPS/WSS，访问配置域名的 `/health` 和 `/admin/`。反向代理必须能访问主机的 loopback Control 端口；另一个桥接网络容器中的 `127.0.0.1` 不是 NAS 主机。
3. 用一个独立客户端登录，分别检查 Control 和 Relay。客户端须能访问选定的 Relay 端口，NAS 或反向代理本身可达不能代替这项验证。
4. 检查升级或 NAS 重启前，确认同一数据卷仍挂载、部署目录路径不变。按[升级与恢复指南](upgrade-and-recovery.md)备份和恢复；不要在停用 Compose 项目时加 `down -v` 删除卷。
