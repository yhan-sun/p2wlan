# 自托管指南

## 部署单元

正式部署使用带有版本、提交和摘要的服务端归档。归档包含：

- p2wlan-control
- p2wlan-relay
- p2wlan-config
- p2wlan-db
- p2wlan-server、install-server.sh、deploy-server.sh
- BUILD-METADATA.txt 和 SHA256SUMS

原生安装直接使用发布二进制；Docker 默认构建已校验的发布源码。两种方式均不需要在宿主机安装 Go 或 Node.js。Linux systemd manager 的安装、升级和 doctor 需要 Python 3 标准库，以固定文件句柄检查和准备私有日志存储；该检查代码随同一归档的 manager 发布，不在线下载。管理台使用 React/TypeScript/Vite 开发，构建后的静态产物由 `go:embed` 编译进 `p2wlan-control`，运行时仍然是单一 Control 进程。

Docker 默认使用 `p2wlan-server-source.tar.gz` 和同名 `.sha256`。包内含完整 `server/` 源码、同版本安装器、构建与生产 Compose 模板，以及 `SERVER-SOURCE.json` 和该元数据的 checksum。元数据绑定固定 tag、源码 SHA、构建上下文和每个源码文件的摘要。校验后，由独立 Compose builder 在容器内构建 Node 管理台和 Go 服务，再用核验后的本地镜像 ID 运行生产服务；首次构建通常比拉取镜像慢，需要可访问构建基础镜像和依赖源。 同一部署重复安装时，如果源码清单、目标平台和本地不可变镜像 ID 都匹配，安装器直接复核镜像标签和两个程序的版本、提交后复用。

发布者可额外提供预构建镜像模式，使用 `p2wlan-server-docker.tar.gz`、`SERVER-IMAGE.json` 及各自 checksum，绑定 GHCR 多架构固定摘要。引导入口只有显式指定 `--docker-mode image` 才使用该模式；默认源码部署不依赖这些可选资产或 GHCR 应用镜像。 新服务端标签默认尝试构建和验收这组资产，仓库变量 `SERVER_PUBLISH_IMAGE=false` 可关闭。

## 支持环境

固定 `server-vX.Y.Z` 原生归档主要在 **Linux + systemd（Ubuntu 22.04）** 上完整验证；Docker 部署基于 Linux Docker Engine 与 Compose v2，使用内置非 root 运行容器，适合跨发行版部署。CI 另外在 Ubuntu 20.04 容器中验证静态服务端二进制兼容，在 Windows 上运行 Go 单元测试。正式部署优先选择受支持的 Linux 发行版或 Docker 方式，并提前核对端口放行、反向代理与 HTTPS/TLS 证书配置。

## 安装

### 一条命令部署

登录 Linux 服务器，复制下面一整行运行，无需 clone 仓库、手动下载部署包或安装 Go / Node.js：

    curl -fsSL https://raw.githubusercontent.com/yhan-sun/p2wlan/main/scripts/bootstrap-server.sh | sudo bash

这一下载入口需要系统已有 `curl` 和 `sudo`；root 终端可去掉 `sudo`。首屏先选择 `1` 直接安装（原生 systemd）、`2` Docker 部署（默认）或 `0` 退出，然后检查并询问是否安装该方式的缺失依赖。直接安装准备原生运行工具；Docker 方式准备 Docker Engine / Compose。自动准备环境支持 Ubuntu 22.04 / 24.04 / 26.04、Debian 12 / 13 的 amd64 / arm64 systemd 主机，Docker 使用官方 apt 源；其他 Linux 主机可在自行准备好对应运行环境后使用。

脚本只发现非 draft、非 prerelease、包含所选方式资产的正式 `server-vX.Y.Z`，并自动使用其中发布时间最新的一项；不再显示版本菜单。需要复现或固定版本时传 `--version server-vX.Y.Z`。直接安装要求与主机架构匹配的原生归档及同名 checksum；默认 Docker 要求源码部署包及同名 checksum 均上传完成。显式镜像模式另要求 Docker 部署包、镜像元数据及各自 checksum。确定版本后下载同一 tag 的包，校验摘要与发布身份，再运行包内向导。按提示填写路径、Relay 地址和可信 TLS 文件，完成配套配置、启动与健康检查。整个流程通过当前终端交互，支持从 `curl` 管道启动。

使用内置 edge 的公网 Docker 部署会为 HTTPS 入口预留主机 TCP 80 和 443。安装器使用配置的域名和证书信任链，经本机 HTTPS 端口请求 Control 的 `/health`，收到 HTTP 200 后才报告成功。ACME 钩子保存在 Certbot 管理目录中，仅注册到选中的证书。续期会按原运行状态重建受影响的容器，并核对 HTTPS 和 Relay 端口实际提供的证书指纹。已有的托管全局钩子会迁移，原续期配置保存在专用钩子目录；检测到自定义钩子时会提示整合。


这个入口要求 `main` 已提供 `bootstrap-server.sh`，并已有包含对应安装器与资产的正式服务端 Release。脚本分别按原生归档和 Docker 资产筛选，只有原生归档的版本不会被 Docker 方式选中；历史归档仍须具备相应安装器接口。查找不到匹配发布或校验失败时会停止，不回退到未校验源码部署。支持相应安装功能的 Docker 与原生 systemd 发布包均可在公网部署向导内自动申请并续期 Let's Encrypt 证书，也可以继续使用自带证书。原生自动模式配置宿主 nginx；自带证书模式由部署者维护 HTTPS/WSS 反代。

引导脚本的 `main` 地址用于获取当前安装入口；实际程序、源码和 Docker 模板来自一个已经解析并固定的 Release。需要固定复现时显式指定方式和 tag，例如选择默认的 Docker 源码构建：

    curl -fsSL https://raw.githubusercontent.com/yhan-sun/p2wlan/main/scripts/bootstrap-server.sh | sudo bash -s -- --method docker --version server-vX.Y.Z --interactive

直接安装将 `--method docker` 换为 `--method native`。Docker 的 `--docker-mode build` 是默认值，无额外选择菜单；只有所选版本另有镜像资产时，才可显式加 `--docker-mode image` 使用预构建镜像。

自动发现按 GitHub 返回的顺序每页查 10 条（最多 500 条；目录查询共享约 45 秒等待预算），在首个含匹配发布的页面内按发布时间选最新的完整包，不再等待后续页。传输中断或 HTTP/2 错误时会尝试 HTTP/1.1，证书校验保持启用。需要固定或回退版本时，使用上面的明确版本命令绕过版本比较。无人值守默认安装最新完整发布；建议用 `--method` 明确方式，未传时默认 Docker；允许安装缺失依赖时再加 `--install-deps`，需要复现时再传 `--version`。Docker 示例：

    curl -fsSL https://raw.githubusercontent.com/yhan-sun/p2wlan/main/scripts/bootstrap-server.sh | sudo bash -s -- \
      --method docker --docker-mode build --version server-vX.Y.Z --non-interactive --install-deps \
      --dir /opt/p2wlan-docker --relay-endpoint tls://relay.example.com:18081 \
      --tls-cert /etc/ssl/p2wlan/fullchain.pem --tls-key /etc/ssl/p2wlan/privkey.pem

**慢速下载。** 正式发布归档默认没有总下载时限；保持传输即可继续，连接超时为 15 秒，持续 90 秒低于 1 B/s 才判定传输停滞。网络中断后同一来源最多重试三次并尝试 HTTP Range 断点续传，不支持 Range 时最多从头重试一次。切换镜像与 GitHub 时丢弃旧来源的部分文件，完整包依旧必须通过原有 SHA-256 和包内校验。版本列表、签名索引及 checksum 仍使用较短时限。无人值守部署如需总时限，可传 `--download-timeout 3600`（0 表示默认无总时限，其他允许 300–21600 秒），也可设 `P2WLAN_DOWNLOAD_TIMEOUT`；该预算包含同一归档的所有来源与重试，不包含依赖安装或容器镜像拉取。原生安装器、管理器在线升级和 SSH 部署助手同样支持此归档参数，已发布旧版本的脚本需更新后才能使用。

**镜像与离线。** 默认不假定存在国内镜像，也不需要注册表帐号。官方 bootstrap 的对象域名、发行公钥和镜像仓库默认值当前留空；只有经确认的公共入口和公钥以源码更改发布后，原仓库的一行默认命令才会自动使用它们，其他仓库不会继承。若维护者已配置对象镜像，可用 `--asset-mirror HTTPS_BASE`（或 `P2WLAN_ASSET_MIRROR`）先从镜像取包；镜像超时、内容不符则回到同版本 GitHub 资产。无独立公钥时，版本和 SHA-256 只取自官方 GitHub 分发索引，或旧版的 GitHub Release 及其校验文件。不会相信镜像自己的 `.sha256`。只添加 `--use-index` 可试用轻量官方索引。未同步的版本仍可用原入口安装。

若维护者在独立可信渠道提供了 **服务端分发公钥**，可再传 `--index-key BASE64`（或环境变量 `P2WLAN_DISTRIBUTION_PUBLIC_KEY`）。此时可从镜像读取单个 `distribution-index.signed.json`（同时包含索引与签名），用预先信任的公钥验证索引原始字节，失败则重试同一签名策略的 GitHub 源，绝不改用无签名列表。需 Python 3、支持 Ed25519 的 OpenSSL 和正确系统时间。仅接受过去 24 小时内或至多超前 5 分钟签发的索引；该窗口内旧签名快照并不会自动失效。已知最近可信签发时间时可用 `--index-not-before UTC_EPOCH` 禁止更早快照；可复现部署应另行固定 tag。不要从提供 bootstrap 和二进制的同一不可信镜像临时抄取公钥或摘要。

原生离线安装：先在可信设备独立获得固定版本的 SHA-256 和已验证的 bootstrap，把该架构的归档放进本地目录。先执行 `bash bootstrap-server.sh --method native --version "$TAG" --offline-dir "$DIR" --bundle-sha256 "$TRUSTED_SHA256" --dry-run`，再在备好依赖的 Linux 主机上按需去掉 `--dry-run`。离线时不查询目录，也不安装缺失依赖；不会因无法联网而跳过校验。同一组参数也可离线验证 Docker 部署包，但不是离线构建镜像。只想避开 GitHub 又可访问 R2，可把 `--offline-dir` 换为 `--asset-mirror` 并保留独立 SHA。

预构建 Docker 模式支持 `--image-mirror REGISTRY/NAMESPACE/REPO`（可重复）与 `--offline-image`（本地须已有正确 RepoDigest）；能力取决于对应已发布包内安装器。后者不代表 nginx、证书申请等外部依赖离线，旧包不支持这些参数时会明确报错。国内 registry 须由维护者事先配置并同步对应多架构 digest；不修改 Docker 的 daemon.json。R2 上的 Docker 部署包仅含安装器与镜像清单，不是 OCI 镜像归档。

验证国内部署时，先用已经从可信渠道核验过的 bootstrap 执行一次演练。以下三个变量分别是已上线对象镜像的 HTTPS 地址、独立获得的分发公钥，以及已同步同一 digest 的容器仓库；它们不是默认存在的服务：

    bash bootstrap-server.sh --method docker --docker-mode image --dry-run \
      --asset-mirror "$OBJECT_MIRROR_URL" --index-key "$TRUSTED_DISTRIBUTION_PUBLIC_KEY" \
      --image-mirror "$SERVER_IMAGE_REPOSITORY"

这里的演练验证发布包及安装器接口，不拉取镜像层；正式部署需可访问对应 registry，并在使用私有仓库时预先登录。手动分发流程和配置名称见[发布契约](../reference/release-contract.md)。

直接安装示例：

    curl -fsSL https://raw.githubusercontent.com/yhan-sun/p2wlan/main/scripts/bootstrap-server.sh | sudo bash -s -- \
      --method native --version server-vX.Y.Z --non-interactive --install-deps --start \
      --root /opt/p2wlan-server --config-dir /etc/p2wlan --data-dir /var/lib/p2wlan \
      --relay-endpoint tls://relay.example.com:18081 \
      --tls-cert /etc/ssl/p2wlan/fullchain.pem --tls-key /etc/ssl/p2wlan/privkey.pem

两种方式共用 `--relay-endpoint`、`--tls-cert`、`--tls-key`、`--control-port`、`--metrics-port`、`--dev-localhost`、`--no-start`；`--repo` 选择发布仓库。目录和运行参数分别如下，传入另一方式的专用参数会被拒绝：

| 方式 | 专用参数 | 默认路径 |
| --- | --- | --- |
| 直接安装 `native` | `--root`、`--config-dir`、`--data-dir`、`--start` | 程序 `/opt/p2wlan-server`；配置 `/etc/p2wlan`；数据 `/var/lib/p2wlan` |
| Docker `docker` | `--docker-mode build\|image`、`--dir`、`--publish-host`、`--wait-timeout`、`--edge-mode builtin\|nginx\|external`、`--panel-domain` | 持久目录 `/opt/p2wlan-docker`；默认 `build`；默认使用内置 edge |

引导入口的无人值守部署默认安装并启动；`--no-start` 只准备原生安装或 Docker 部署文件。`--dry-run` 查询发布、下载并校验所选方式的包，但不安装依赖、不执行包内安装器或启动服务；主机仍须已有 Python 3 和 curl。它不能替代服务与公网连通性验收。

### 完整交互流程

1. **选择安装方式。** 首屏 `1` 是直接安装到系统、`2` 是 Docker 部署（默认）、`0` 退出。选择发生在依赖安装之前。
2. **检查对应环境。** 识别系统与架构，检查该方式所需工具。缺少依赖时选 `1` 安装或 `0` 退出，默认 `1`；已有可用环境会直接复用。原生分支使用 systemd，Docker 分支检查 Engine / Compose。
3. **获取最新发布版本。** 脚本在首个符合要求的页面选择发布时间最新的正式服务端 Release，不显示版本列表、也不要求输入编号。显式 `--version` 则使用指定 tag。随后下载并校验同 tag 的对应包。
4. **确认持久路径。** 原生分支分别确认程序、配置与数据目录；Docker 分支确认一个持久部署目录，默认值见上表。已有部署进入保留配置和凭据的升级流程。
5. **选择部署模式。** 新部署选择公网服务或本机测试。公网服务使用真实证书；本机测试生成短期 loopback 测试证书，不面向公网客户端。
6. **填写 Relay、HTTPS 入口和 TLS。** 公网模式先选 HTTPS 入口：`1` 使用内置 edge（自动生成 nginx 配置，默认占用 80/443），`2` 自动配置宿主机 nginx（监听 80/443，把 `/` 反代到 Control，需要 root 权限；随后可填写面板域名，默认与 Relay 主机相同），`3` 复用已有 nginx/反向代理（只停止 edge，不改现有 nginx）。随后选证书来源：`1` 自动申请 Let's Encrypt 证书（HTTP-01，需要域名和 80 端口，签发后自动续期，ACME 邮箱可留空跳过）、`2` 自签名证书（Relay 是 IP 或主机名时可用，无需域名和邮箱，生成 `config/relay-ca.crt` 供 Relay 客户端信任；不用于 Control HTTPS/WSS 客户端）、`3` 使用已有证书文件。自动申请要求证书域名与 Relay 主机名一致；使用已有证书时依次填写完整证书链和匹配私钥的 PEM 路径。内置入口下面板与 Relay 共用同一份证书；复用现有 nginx 时，P2WLAN 只保留 Relay 的 TLS 证书，面板 TLS 由现有代理负责。
7. **确认内部端口。** Control 内部 HTTP 默认 `18080`、Relay 健康检查默认 `18082`，Relay 端口默认 `18081`。Docker 还确认 Relay 发布绑定 IP，公网默认 `0.0.0.0`。Docker 的网页入口默认使用 TCP 80 和 443，可以在公网部署摘要选 `3` 更改；已有部署还可在摘要选 `4` 更改 Relay/Control 主机端口，公网部署可在摘要选 `5` 在内置 edge 与现有 nginx 之间切换。原生部署的 Control 监听 loopback。
8. **选择执行方式并确认摘要。** 启动方式选 `1` 安装并启动、`2` 只准备，默认 `1`。摘要列出固定版本、目录、Relay、端口、TLS 文件和执行方式，Docker 还列出源码身份或显式选择的镜像身份，不显示秘密；最后选 `1` 确认、`2` 重填、`0`／`q` 取消。已有部署保留凭据、证书和数据库；重填只调整允许的端口、HTTPS 入口与执行选项。
9. **设置管理员账号。** 支持账号登录的服务端版本在首次交互部署确认后询问管理员账号（默认 `admin`）并要求两次隐藏输入密码。密码为 12–72 个 UTF-8 字节，配置文件保存加盐哈希。升级沿用已有凭据。无人值守安装默认使用独立管理令牌。
10. **自动执行并交付入口。** 原生分支安装已校验的二进制和 systemd unit；默认 Docker 分支运行独立 Compose builder，先构建管理台再构建 Go 服务，核验本地镜像 ID、标签和二进制版本；显式镜像模式才拉取固定摘要。新部署生成匹配的 Control/Relay 配置。立即启动会等待健康检查，失败时报告排查入口；只准备不会声称服务已经健康。完成后显示本机 Control、Relay、管理台、凭据文件位置和对应方式的管理命令。

Docker 在初装和升级时检查主机监听和 Docker 已发布的端口，并识别本部署正在运行的 Control、Relay 和网页入口。Relay 或 Control 主机端口被其他服务占用时，安装器直接提示输入新的 Relay/Control 端口，并在写入配置前重新检测；不会等到 `docker compose up` 才以绑定失败退出。网页端口冲突沿用菜单处理：选 `1` 可以保留原网站并给 P2WLAN 换端口。例如选 HTTP `8080` 和 HTTPS `8443` 后，后台地址为 `https://你的域名:8443/admin/`。公网访问需要在防火墙和云安全组放行选定的端口。无人值守部署遇到 Relay/Control 冲突时会在构建前退出并提示可用的 `--relay-endpoint`／`--control-port` 参数；网页端口可传 `--http-port 8080 --https-port 8443`。如果 80/443 已由现有 nginx 使用，可使用 `--edge-mode nginx` 让脚本接管一个专用站点，或用 `--edge-mode external` 只停止 edge、由你维护代理。

也可以手动释放端口后选 `2` 重新检测。如果向导能核实占用端口的容器或 systemd Web 服务，会提供选项 `3`。输入显示的完整名称后，向导会再次核对占用者并停止该服务。宿主 nginx 模式在构建或拉取前检查 TCP 80/443 的实际监听者；只有确认由 nginx 持有的端口才可共用，其他服务保持不变，可选择内置 edge 使用备用端口（例如 8080/8443）。如果上次宿主 nginx 部署失败且尚未生成受管理站点，重新运行时可用 `--edge-mode builtin --http-port 8080 --https-port 8443` 切换，同时保留现有证书和配置。无人值守模式遇到冲突会在激活部署前退出。Certbot standalone 首次签发和续期仍需要公网 TCP 80。如果 80 要长期留给其他网站，新部署可选择已有证书或自签名证书。使用自签名证书时，Relay 客户端需要信任生成的 `config/relay-ca.crt`；daemon 的 Control HTTP/WSS 只信任内置公有根证书，不加载系统或自签 CA，因此 Control 的 HTTPS 入口仍需使用公网受信任证书。

### 自动配置宿主机 nginx（80/443）

选择 `--edge-mode nginx`（向导里的 `2`）后，安装器会：

- 如果宿主机没有 nginx，用 apt 安装；已有 nginx 则复用。
- 写入专用站点 `/etc/nginx/conf.d/p2wlan-<hash>.conf`，把 `/`、`/admin/`、API 和 WebSocket 全部反代到 `127.0.0.1:<Control端口>`。
- 检查 `nginx -t` 后 reload；不覆盖其他站点。若已有站点已经声明同一域名，交互模式会显示站点路径，要求完整输入路径确认后才停用该站点（可从输出的恢复命令还原），非交互模式会在构建前中止。
- `--tls-mode auto` 时通过 nginx 的 ACME webroot 申请证书，并在续期后 reload nginx；`files`/`selfsigned` 使用 `config/tls.crt` 和 `config/tls.key`，不会重新签发。
- `--panel-domain p2wlan.example.com` 可以让面板和 Control 使用独立子域名，而 Relay 继续使用 `--relay-endpoint` 的主机名；新部署的自动证书会同时包含两个域名，自签名证书也会写入两个 SAN。已有证书若未覆盖子域名，需要改用 Cloudflare Full 模式或自行换证书。
- 切回 `external` 会删除这个专用站点文件；切回 `builtin` 前需先停止宿主机 nginx，避免与内置 edge 抢占 80/443。

示例：

    curl -fsSL https://raw.githubusercontent.com/yhan-sun/p2wlan/main/scripts/bootstrap-server.sh | sudo bash -s -- \
      --method docker --edge-mode nginx --non-interactive --install-deps \
      --dir /opt/p2wlan-docker --relay-endpoint tls://relay.example.com:18081 \
      --tls-mode auto --tls-domain relay.example.com --tls-email ops@example.com

已有部署可在摘要选 `5`，再选 `2`，由安装器移除内置 edge 并写入宿主机 nginx 站点。

### 复用现有 nginx/反向代理

> 域名解析到 Cloudflare 等 CDN 时，代理默认只接受 80/443 和有限的 HTTPS 端口，不会转发 6667、6669、18081 等自定义端口。面板可改用代理支持的 HTTPS 端口，Relay 的 TCP/UDP 端口必须使用 **DNS only** 的主机名；详见[排障指南](troubleshooting.md#公网入口与-cdn代理端口)。

如果主机已有 nginx、Caddy 或云负载均衡终止 HTTPS，Docker 部署可以选择外部入口，不再创建内置 edge，也不占用 80/443：

    sudo bash scripts/install-server-docker.sh --source "$PWD" --interactive --edge-mode external

无人值守示例复用已有证书，只让 P2WLAN 使用其中的 Relay 证书：

    curl -fsSL https://raw.githubusercontent.com/yhan-sun/p2wlan/main/scripts/bootstrap-server.sh | sudo bash -s -- \
      --method docker --edge-mode external --non-interactive --install-deps \
      --dir /opt/p2wlan-docker --relay-endpoint tls://relay.example.com:18081 \
      --tls-mode files --tls-cert /etc/ssl/p2wlan/fullchain.pem --tls-key /etc/ssl/p2wlan/privkey.pem

外部入口模式的行为：

- Control 仍只发布到 `127.0.0.1:<Control端口>`，由现有代理转发；不会启动 edge 容器，也不会检查或占用网页端口。
- Relay 仍需一份 TLS 证书；`--tls-mode files` 会复制现有证书到 `config/`，不会重新签发；`--tls-mode selfsigned` 会生成新的本地 CA 证书供 Relay 使用。
- 不支持 `--tls-mode auto`：HTTP-01 standalone 需要占用公网 TCP 80，与现有 nginx 冲突。请使用已有证书或在 P2WLAN 外部完成 ACME。
- 已有部署可以用 `--edge-mode external` 停用并移除内置 edge，`config/edge/nginx-*.conf` 和证书文件会保留；之后可用 `--edge-mode builtin` 恢复内置入口。
- 外部代理必须支持 WebSocket 升级，并把 `Host`、`X-Forwarded-Proto` 和客户端地址传给 Control。示例：

```nginx
server {
    listen 443 ssl;
    server_name relay.example.com;
    ssl_certificate     /etc/ssl/p2wlan/fullchain.pem;
    ssl_certificate_key /etc/ssl/p2wlan/privkey.pem;
    location / {
        proxy_pass http://127.0.0.1:18080;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }
}
```

认证仍在 Control，外部代理只负责 TLS 和转发。Relay 的 TCP/TLS 端口仍须直接放行到 P2WLAN，不能依赖面板的 443 代理。

要让面板直接使用标准 80/443，可先停掉 nginx，用 Certbot standalone 为域名签发证书，再写入上面的配置并把证书路径改为 `/etc/letsencrypt/live/<域名>/`：

    sudo apt-get install -y nginx certbot
    sudo systemctl stop nginx
    sudo certbot certonly --standalone -d relay.example.com
    sudo rm -f /etc/nginx/sites-enabled/default
    # 写入监听 80/443 的反向代理配置，proxy_pass 指向摘要中的 Control 端口
    sudo nginx -t && sudo systemctl enable --now nginx

如果域名仍由 Cloudflare 代理，面板可以继续走 443，但 Relay 的 TCP/UDP 端口必须使用 DNS only 的主机名；否则 6669 等端口不会经过 Cloudflare。

已有部署不会重新询问并生成一套新 JWT、管理台或 Relay 凭据；向导展示已保存的配置，让部署者确认升级和启动方式。升级时可显式修改 Relay/Control 端口（摘要选 `4`，或传 `--relay-endpoint tls://原主机:新端口`、`--control-port 新端口`）；安装器只改写端口字段和匹配的 Relay catalog、撤权 feed 与现有 HTTPS 入口，不轮换凭据、证书或数据库，并重建 Control/Relay/edge 容器以加载新配置。Relay 主机名仍须与证书 SAN 一致，因此只改端口，不改证书覆盖的主机名。已有公网部署也可在摘要选 `5` 在内置 edge、宿主机 nginx 与现有 nginx 之间切换；切到外部入口会移除 edge 容器但保留 `config/edge/nginx-*.conf` 和证书，便于之后恢复。更换 TLS 或调整其他既有参数仍按下文的配置与证书维护步骤显式进行。

下面是选择 Docker 的新公网部署输入示例，省略环境准备、下载过程和实际版本号；域名与证书路径应替换为自己的值。带默认值的项目可直接按回车接受：

```text
阶段一：选择安装方式
  1) 直接安装（Linux + systemd，不需要 Docker）
  2) Docker 部署（Compose 本机源码构建）
  0/q) 取消并退出
安装方式 [2]: 2
已选择最新正式版本：server-vX.Y.Z
[1/7] 部署目录
部署目录 [/opt/p2wlan-docker]: /opt/p2wlan-docker
[2/7] 部署模式
部署模式 [1]: 1
[3/7] Relay 公告地址
Relay主机（主机名或IP）: relay.example.com
Relay端口 [18081]: 18081
[4/7] HTTPS 入口与 TLS 证书
HTTPS入口 [1]: 1
证书链路径: /etc/ssl/p2wlan/fullchain.pem
私钥路径: /etc/ssl/p2wlan/privkey.pem
[5/7] 监听端口与 Relay 绑定
Control端口 [18080]: 18080
metrics端口 [18082]: 18082
Relay绑定IP [0.0.0.0]: 0.0.0.0
[6/7] 启动方式
启动方式 [1]: 1
[7/7] 部署摘要
  1) 确认部署  2) 重新填写配置  3) 更改网页 HTTP/HTTPS 端口  0/q) 取消
确认部署 [1]: 1
```

字段格式、端口冲突或文件路径有误时会要求重填；Docker 配置向导中的每个输入步骤都可输入 `q`（或 `取消`）退出；终端编码不是 UTF-8 时也能识别 `q`。证书链、私钥匹配、主机名与有效期仍须通过配置生成器的实际检查；完成本机健康检查后，还需验证外部 HTTPS/WSS、Relay TLS 和真实客户端业务连通。

### 直接使用 Docker 部署包

主机需要 Python 3、本机运行的 Docker Engine 和 Compose v2；当前安装器使用 rootful Linux Engine，不支持远程 Docker context、rootless 或用户命名空间映射，也不自动安装 Docker。自动准备环境应使用前面的一行引导入口。

需要手工传递部署包时，从同一个固定 Release 下载源码包及 checksum，先校验再解包；安装器的 `--source` 指向含 `SERVER-SOURCE.json` 的包根目录：

    sha256sum -c p2wlan-server-source.tar.gz.sha256
    mkdir p2wlan-server-source
    tar -xzf p2wlan-server-source.tar.gz -C p2wlan-server-source
    cd p2wlan-server-source
    sudo bash scripts/install-server-docker.sh --source "$PWD" --interactive

向导验证源码 manifest 和每个文件摘要，确认后把源码保存在持久目录 `sources/<source_sha>/`，再通过 `compose.build.yml` 的独立 builder 构建镜像。构建会执行管理台锁文件安装、typecheck 和 production build，然后编译 Go 程序；宿主不运行 Node 或 Go。构建与运行使用不同 Compose 文件，builder 不读取运行服务的私有 env 文件。

首次部署填写 Relay 的 `tls://host:port` 地址、HTTPS 入口和证书来源。选择自动申请时，安装器用 certbot 以 HTTP-01 standalone 签发证书，写入 `config/tls.crt` 与 `config/tls.key`，并注册续期钩子；选择已有证书时改用你提供的路径。配置生成器在核验后的镜像中运行，自动生成匹配的 Control/Relay 凭据；安装器保存持久配置和数据库，启动生产 Compose 服务，并在内置 edge 模式下等待 HTTPS 健康检查。复用现有 nginx 时不启动 edge，也不会自动申请 HTTP-01 证书：请选择 `--tls-mode files` 复用已有证书，或选择自签名证书供 Relay 使用。

显式预构建镜像部署使用前面的一行入口并加 `--method docker --docker-mode image --interactive`；对应 Release 必须额外提供 Docker 部署包和 `SERVER-IMAGE.json`。直接使用该可选包时，也可向安装器提供 `--version server-vX.Y.Z` 或明确的 `--image repository@sha256:...`；镜像仓库必须允许主机读取。源码部署不需要 GHCR 应用镜像登录，但构建仍需下载基础镜像、npm 和 Go 依赖。

`--dir` 选择持久部署目录；重复运行保留已有配置、凭据和数据库，升级前仍应备份。`--dev-localhost` 使用仅用于隔离测试的 loopback 证书，不适合公网客户端。`--no-start` 完成镜像和配置准备，不启动 Control/Relay；`--wait-timeout` 设置启动健康检查期限。安装器的 `--dry-run` 校验本地输入并展示计划，不调用 Docker、下载元数据或写入持久部署目录，不作为构建成功或 TLS 已验证的证据。

部署目录保存 `compose.yml`、唯一的 Compose 运行参数文件 `.env`，以及 `config/` 下的服务配置、TLS 文件和持久 `data/`；内置 edge 模式还保存 `config/edge/nginx-<端口>.conf`。`.env` 的 `P2WLAN_EDGE_MODE` 记录 `builtin` 或 `external`，内置模式另有 `COMPOSE_PROFILES=edge` 与证书来源。源码模式还保存 `sources/<source_sha>/` 与构建所用模板；`.env` 记录安装模式、源码目录、构建镜像名及实际运行的本地镜像 ID。升级时重新运行一行命令，默认使用最新完整发布；已有源码和 Docker 构建缓存可复用，凭据、证书和数据库不会重新生成（显式更改端口时只改写端口字段）。

在部署目录执行 `sudo docker compose ps`、`sudo docker compose logs -f` 或 `sudo docker compose down` 管理服务；默认安装会启动服务，再次运行会读取已有配置并等待服务健康。不要删除 `config/data/` 来更新服务，也不要在日志或工单中公开 `.env` 和服务配置内容。

首次安装会将证书与私钥复制为 `config/tls.crt` 和 `config/tls.key`。自签名模式另外生成 `config/relay-ca.crt`：桌面客户端可在 JSON 配置中把 `relay.ca_cert_path` 指向该文件，或使用已由系统证书存储信任的 Relay CA；该字段只影响 Relay，不适用于 Control HTTPS/WSS（Control 只信任内置公有根证书）。未信任时 Relay TLS 校验失败，浏览器访问面板也会提示证书不受信任。Windows 开机服务的机器级配置不接受 `relay.ca_cert_path`，限制见 [Windows 远程开机](remote-wake.md)。自动申请模式下，`certbot.timer` 在到期前续期，`/etc/letsencrypt/renewal-hooks/` 中的钩子会停用 edge、更新这两个文件、重启 Relay 并恢复 edge，无需手工操作；可用 `sudo certbot renew --dry-run` 验证续期链路。自带证书模式不会自动续期：替换部署目录中的这两个文件并保持原 UID/GID 和 `0600` 权限，执行 `sudo docker compose restart relay`，需要面板同步时再 `sudo docker compose restart edge`。

### 原生 systemd 交互安装

登录 Linux 服务器，在仓库目录运行：

    sudo bash scripts/install-server.sh

无参数时进入终端向导，也可显式使用 `--interactive`。首次同机部署 Control + Relay 时，按提示填写固定的 `server-vX.Y.Z`、客户端可访问的 `tls://host:port` Relay 地址，选择自动申请或使用已有证书。自动申请要求 Relay 为公网域名（不是 IP），DNS 解析到服务器，且 TCP 80/443 可由宿主 nginx 使用；可选填 ACME 账户邮箱。已有证书需填写完整证书链与匹配私钥，覆盖 Relay 主机名且在有效期内；公网客户端还必须信任其签发链。

主机须已运行 systemd。缺少 Python 3、curl、OpenSSL 等工具时，向导可提示使用 `apt-get` 或 `dnf` 安装；无人值守安装可显式加 `--install-deps`。没有支持的包管理器时，先按脚本提示安装所缺工具。

向导先校验发布包与配置，再生成匹配的 JWT、管理台令牌、Relay 签票密钥和撤权凭据，安装 systemd 服务，最后启动并等待本机健康检查。秘密只写入受保护的配置文件，不打印到终端。重复运行保留已有配置和数据；已有配置需要修复时不会通过重新生成来轮换凭据。选择不启动或传入 `--no-start` 时，只安装，不启用或重启服务。

此安装流程要求同一归档内的 manager 支持 `update --no-restart`；首次生成配套配置还要求生成器支持 `--config-dir` 和 `--data-dir`。不具备相应接口的历史归档会在写入持久配置和安装服务前被拒绝，须选择包含这些接口的固定服务端发布包。

Control 保持 loopback HTTP 监听。自动申请模式用 Certbot webroot 签发、由单独的 nginx 站点提供 HTTPS/WSS；通过 nginx 配置、证书和本机 HTTPS 健康检查后启用系统 Certbot 续期定时器。续期钩子仅处理本次部署的证书，以 p2wlan 服务账号更新 Relay 证书，只重启活动 Relay 并重载活动 nginx。自动模式需要安装并启动服务，不支持 `--no-start`。使用已有证书仍须自行维护可信 HTTPS/WSS 反代。安装器不会修改防火墙或自动停止占用 80/443 的其他服务；如冲突，选择已有证书配合外部反代，或在部署前手动解决冲突。`--dev-localhost` 只用于隔离的本机测试，其证书不受正式客户端信任。

### 原生固定版本与无人值守安装

脚本可按明确版本下载同一 tag 的归档和 checksum。交互时只需预填版本：

    sudo bash scripts/install-server.sh --version server-vX.Y.Z --interactive

无人值守首次同机部署需要显式提供 TLS 配置；将示例版本、地址和路径替换为实际值：

    sudo bash scripts/install-server.sh --non-interactive \
      --version server-vX.Y.Z --role all \
      --relay-endpoint tls://relay.example.com:18081 \
      --tls-cert /etc/ssl/p2wlan/fullchain.pem \
      --tls-key /etc/ssl/p2wlan/privkey.pem --start

自动 TLS 无人值守示例（需要含该功能的正式归档、域名解析及 TCP 80/443）：

    sudo bash scripts/install-server.sh --non-interactive \
      --version server-vX.Y.Z --role all \
      --relay-endpoint tls://relay.example.com:18081 \
      --tls-mode auto --tls-domain relay.example.com --start --install-deps

自动申请只用于新部署；重新执行已有部署会保留现有证书、站点与数据，不自动转为另一种证书管理方式。首次签发及续期需要正常访问 ACME 服务；`sudo certbot renew --dry-run` 可检验公开 HTTP-01 续期链路。旧版归档不支持上述新参数时须使用新版，不能用新版 bootstrap 强行为旧安装器增加能力。

已有下载包可用 `--archive FILE` 代替 `--version`。归档旁必须保留同名 `.sha256` 文件；安装器从已校验的同一归档提取 manager 和配置生成器，不依赖脚本旁另有 manager，也不从 `main` 或其他可变分支补取文件。使用发布包内的脚本时，先校验并解包对应架构的完整归档：

    sha256sum -c p2wlan-server-linux-amd64.tar.gz.sha256
    tar -xzf p2wlan-server-linux-amd64.tar.gz
    sudo bash ./install-server.sh --archive p2wlan-server-linux-amd64.tar.gz --interactive

可使用 `--root DIR --config-dir DIR --data-dir DIR` 指定绝对安装、配置和数据目录，或加 `--dry-run` 仅校验归档摘要、内部文件和元数据并查看计划；dry-run 不执行包内程序或验证部署配置。未启用交互时，脚本不会读取终端输入，默认不启动服务；无人值守任务应传入 `--non-interactive` 和所需参数，需要启动时显式加 `--start`。

## 网络边界

Docker 公网部署的 Control HTTP 只发布到 loopback。内置 edge 容器通过选定的网页端口提供 HTTPS 和 WebSocket；`--edge-mode external` 或原生部署由宿主 nginx（自动 TLS）/现有 HTTPS 反向代理（已有证书）转发到该 loopback 地址。Relay 使用独立的 TLS 入口，Relay 的 metrics 和 readyz 监听 loopback。

推荐的最小公网入口：

| 入口 | 用途 | 公开 |
| --- | --- | --- |
| HTTP 网页端口（默认 80） | 跳转至配置的 HTTPS 地址 | 是 |
| HTTPS 网页端口（默认 443） | Control API、WebSocket、可选 `/admin/` | 是 |
| TCP/TLS 18081（默认，可改） | Relay 数据连接 | 是 |
| UDP 18081 | 可选的认证 UDP Relay，使用相同的公网端口 | 启用时公开 |
| HTTP 18080 | Control 内部监听 | 否 |
| HTTP 18082 | Relay metrics、readyz | 否 |

原生自动模式由宿主 nginx 提供 HTTPS/WSS，HTTP-01 必须可通过公网 TCP 80 访问；已有证书模式由外部反代提供 HTTPS，80 是否开放取决于对应 ACME 或跳转策略。Control 与 Relay 分机时，撤权 feed 使用 HTTPS 和独立 Bearer token。JWT、设备凭据、Relay ticket、票据签名密钥和 TLS 私钥各有独立用途。

启用 UDP Relay 时，在私有 `relay.env` 设置 `RELAY_UDP_BIND=:18081`，并在防火墙放通与 Relay catalog 端点相同的 UDP 端口。独立 Docker 部署可以把 `deploy/selfhost/compose.udp-relay.yml` 与当前 Compose 配置一起加载，将 UDP 发布到指定的 Relay 主机地址。UDP 流量应直接到 Relay 容器或原生进程。

## 配置

交互安装器复用发布包内的 `p2wlan-config` 生成匹配的 Control/Relay 配置，无需手工拼接密钥和 JSON。需要单独生成时，在新目录运行 `p2wlan-config`，参数和环境变量见[配置参考](../reference/configuration.md)。native 模式可用 `--config-dir` 和 `--data-dir` 指定配置中的最终运行路径，便于先在 staging 目录生成再安装；生成器仍只写入 `--output` 的新目录，不创建这些外部运行目录。配置文件和数据库由专用 p2wlan 用户拥有，权限限制为服务需要的最小范围。启动前 `p2wlan-server` 会检查 Relay 所需的 keyring、audience/region、撤权凭据和 TLS 文件；缺失时拒绝启动并提示使用与签名配置匹配的 `p2wlan-config` 补齐，具体恢复步骤见[Relay 配置缺失时恢复](#relay-配置缺失时恢复)。

`p2wlan-config` 会为新部署自动生成独立的随机 `JWT_SECRET`、`CONTROL_ADMIN_TOKEN`、Relay 签票密钥与吊销凭据并写入受保护的配置目录；`p2wlan-server init` 只初始化控制面凭据并创建仍需补齐的 Relay 模板，不会自动生成 Relay 签票密钥、keyring 或 TLS。升级已有部署且缺少 `CONTROL_ADMIN_TOKEN` 时，运行 `sudo p2wlan-server setup --role all` 即可补齐（保留原有 JWT、Relay 与 TLS 凭据）。升级已有部署只重启升级前处于活动状态的服务，原本停止的服务保持停止；需要启动时显式运行 `sudo p2wlan-server start --service control|relay|all`。

支持日志默认存放在数据目录下的独立私有目录（`LOG_UPLOAD_DIR`，权限 `0700`）。运维管理台可通过与 Control 同一可信 HTTPS 入口下的 `/admin/` 访问；只读视图使用 `CONTROL_ADMIN_TOKEN` 或配置的管理员账号密码，注册审批和账号禁用/恢复/封禁还需要独立的 `CONTROL_REGISTRATION_ADMIN_TOKEN` 与 `CONTROL_REGISTRATION_ADMIN_NAME`（不能复用只读令牌）。清空管理台只读令牌和写令牌并重启 Control 后，`/admin` 入口关闭（返回 `404`）。请注意勿将管理令牌与其他秘密混用或写入公开日志/代理日志，更多管理台界面说明和撤销传播边界见[运维指南](operations.md)与[配置参考](../reference/configuration.md)。

Docker 构建使用 `deploy/selfhost/compose.build.yml` 的独立 builder，生产服务使用 `deploy/selfhost/compose.production.yml`；生产模板只运行已核验的本地镜像 ID 或显式固定镜像摘要，不包含 build。`deploy/selfhost/compose.yml` 保留给 CI 和开发验证。默认 Control 只发布到 loopback；运行容器以非 root、只读根文件系统和无额外 capability 运行。源码部署只构建已校验、绑定固定 tag 和提交的发布快照。

Compose 镜像也包含 `p2wlan-db`。在部署目录中，可用运行中的 Control 容器生成一致性 SQLite 快照，输出仍位于私有持久数据目录：

    sudo docker compose exec -T control sh -c 'umask 077; mkdir -p /data/backups; exec p2wlan-db --source /data/p2pnet.db --output "/data/backups/database-$(date -u +%Y%m%dT%H%M%SZ).sqlite"'

快照应另行复制到受保护的独立备份存储。恢复前先停止 Control 和 Relay，用同一固定镜像的 `p2wlan-db --verify` 验证快照，再按原 UID/GID 和私有权限恢复数据库；只有服务完全停止后才处理旧 WAL/SHM 文件。最后启动并检查健康、账号与业务数据。`p2wlan-server backup/restore` 只适用于原生归档的 systemd 管理路径，不管理 Docker 数据卷。

### Relay 配置缺失时恢复

`require-auth is enabled but no ticket keyring configured` 表示 Relay 没有可用的 `RELAY_TICKET_KEYRING_JSON`。保持 `RELAY_REQUIRE_AUTH=true`；补齐 keyring 后还需有匹配的 audience、region、撤权 feed 和 TLS。`setup` 只补齐缺失的管理台凭据，不会自动生成这些 Relay 配置。

如果安装仅有 `init` 模板，尚无 Relay 签名密钥、keyring 和 TLS，先备份现有配置，再从已校验的发布包向新的私有目录生成一对配置：

```sh
sudo /opt/p2wlan-server/current/p2wlan-config --mode native \
  --output /etc/p2wlan-relay-setup \
  --relay-endpoint tls://relay.example.com:18081 \
  --tls-cert /absolute/path/fullchain.pem \
  --tls-key /absolute/path/privkey.pem
sudo install -o p2wlan -g p2wlan -m 0600 /etc/p2wlan-relay-setup/tls.crt /etc/p2wlan/tls.crt
sudo install -o p2wlan -g p2wlan -m 0600 /etc/p2wlan-relay-setup/tls.key /etc/p2wlan/tls.key
sudoedit /etc/p2wlan-relay-setup/control.env /etc/p2wlan-relay-setup/relay.env \
  /etc/p2wlan/control.env /etc/p2wlan/relay.env
```

通过受保护的编辑器，从新 `control.env` 仅合入 `RELAY_CATALOG_JSON`、`RELAY_TICKET_SIGNER_JSON`、`RELAY_TICKET_TTL` 和 `RELAY_REVOCATION_FEED_TOKEN`；保留原 `JWT_SECRET`、`CONTROL_ADMIN_TOKEN`、`DB_PATH`、`LOG_UPLOAD_DIR` 与其他设置。从同一次生成的 `relay.env` 合入 Relay 设置，将其中 TLS 路径改为 `/etc/p2wlan/tls.crt` 和 `/etc/p2wlan/tls.key`。两份环境文件保持 `0600` 并归 `p2wlan` 所有。不要用新生成的整份 `control.env` 覆盖已有配置，也不要通过 shell `source` 加载包含 JSON 的环境文件。

如果 Control 已有签名密钥，应恢复对应的公钥 keyring，不重新生成签名密钥。使用包含 `--print-relay-keyring` 的同版本生成器，可从现有 PKCS#8 PEM 配置导出公钥；替换下面的文件名与 key id 为现有值：

```sh
sudo env RELAY_TICKET_SIGNER_KEY_FILE=/etc/p2wlan/relay-signing.pem \
  RELAY_TICKET_SIGNER_KID=existing-key-id \
  /opt/p2wlan-server/current/p2wlan-config --print-relay-keyring
```

输出仅为公钥 JSON，将完整结果写入 Relay 的 `RELAY_TICKET_KEYRING_JSON`。轮换期间还须提供现有的 `RELAY_TICKET_SIGNER_PREV_KEY_FILE` 与 `RELAY_TICKET_SIGNER_PREV_KID`。使用 `RELAY_TICKET_SIGNER_JSON` 的生成器部署，应优先恢复同次生成的 `relay.env`；不要把私钥 JSON 粘贴到命令参数或公开日志中。旧发布包缺少导出选项时，先按固定版本升级工具。

配置完成后重新加载两端，并验证 Relay 就绪：

    sudo p2wlan-server restart --service all
    sudo p2wlan-server check --service all
    sudo p2wlan-server doctor --service all

### Control 与 Relay 分机

从同一对配置分发：Control 保存 Ed25519 签名私钥，Relay 只需要其 key id 对应的 32 字节公钥。两台机器共享的是独立的 `RELAY_REVOCATION_FEED_TOKEN`，不分发 Control 的 JWT、管理台令牌或签名私钥到 Relay。

将 Relay 的 `RELAY_REVOCATION_FEED_URL` 改为 Control 的可信 HTTPS 地址加 `/api/v1/relay/revocations`，并保证 Relay 可访问它；生成器的 loopback feed 地址只适合同机。Control catalog 中的 `region`、`audience` 必须与该 Relay 一致，`endpoint` 必须是客户端可访问且与 TLS 证书匹配的地址。票据中的设备与网络范围由 Control 签发，不能通过填写 keyring 扩大。Control 在账号禁用/封禁时写入设备凭据和已签发 Ticket JTI 的撤权记录（保留 24 小时）；Relay 按 `RELAY_REVOCATION_POLL_INTERVAL` 同步（默认 30 秒，生成器默认 5 秒），并拒绝已撤销 Ticket、关闭对应中继连接。已配置的撤权 feed 尚未同步或超过 `3 × 间隔 + 10 秒` 未成功同步时，Relay 不会通过 readiness 检查、拒绝新的票据认证并关闭票据认证的中继连接；已建立的 Direct WireGuard 直连会话不经过 Relay，不会被服务端主动终止。

## 验证

Docker 部署在部署目录中检查容器与健康端点：

```bash
sudo docker compose ps
sudo docker compose exec -T control sh -c 'curl -fsS --connect-timeout 3 --max-time 10 "http://127.0.0.1:$PORT/health"'
sudo docker compose exec -T relay sh -c 'curl -fsS --connect-timeout 3 --max-time 10 "http://$RELAY_METRICS_BIND/readyz"'
```

原生 systemd 部署使用运维命令检查服务：

```bash
sudo p2wlan-server verify --service all
sudo p2wlan-server check --service all
sudo p2wlan-server doctor --service all
```

`verify` 核对程序版本与校验摘要，`check` 验证 Control/Relay 本机健康状态，`doctor` 巡检 systemd 单元、凭据、目录权限、SQLite 数据库与磁盘空间；完成服务端检查后，建议再用真实客户端实际登录并互访验证公网入口与 TLS 链路。
