# 发布契约

## 源码到产物的可追溯链

每个正式版本都必须绑定唯一的源码 commit SHA：

```text
源码 SHA → 必需 CI 门禁 → 候选产物与元数据 → 签名 → 摘要清单 → Release → 发布后审计
```

- 客户端版本标签 `vX.Y.Z` 必须指向已经合并进 `main` 的提交，且同 SHA 下的必需 CI 门禁全部通过。
- 发布门禁与 PR 门禁共用 `scripts/quality/check_required_gates.py` 的判定规则：按精确 SHA、权威 `push`/`pull_request` 事件与每个运行明确选定的 `run_attempt` 核验 18 个必需工作流及其组件门禁。手动或定时运行不能替代权威验证；失败、缺失、未验证跳过、重复作业或不完整 API 响应一律阻断；历史取消运行保留在记录中，但同 SHA 已完成且无冲突失败的权威成功可以放行，并在结果中列出被保留的取消记录。
- daemon、服务端与客户端产物内嵌版本、源码 commit、架构与构建标识，可通过 `--version`、诊断接口或构建信息查看。
- 客户端（`vX.Y.Z`）与服务端（`server-vX.Y.Z`）各自独立发版与核对版本身份。

## 客户端发布产物

- 各平台发布任务产出安装包或归档，并写入包含文件名、源码 SHA、tag、平台、架构和 SHA-256 的元数据；汇总任务核验一致后生成 `RELEASE-MANIFEST.json` 并发布。
- 自 `v0.1.170` 起，客户端 manifest（schema 3）同步包含 OpenWrt 24.10 IPK 与 25.12 APK 的全架构原生包。
- Android 正式签名与凭据只在受保护的发布环境中生效。

### 客户端更新签名

- 在仓库 Actions 变量 `P2WLAN_CLIENT_UPDATE_PUBLIC_KEY` 中配置 Ed25519 的 32 字节原始公钥，在受保护的 `client-update-signing` 环境 Secret `P2WLAN_CLIENT_UPDATE_PRIVATE_KEY` 中配置同一密钥对的未加密 PKCS#8 PEM 私钥。两者均为单行标准 Base64（保留填充）。公钥只随 Android、macOS、Windows 和 Linux 桌面正式构建嵌入；私钥只交给发布前的清单校验步骤，不放入源码、构建参数或产物。
- `verify_release_set.py --sign-client-update-if-configured` 校验整套候选产物后，从已核实的 Android arm64 APK、macOS 双架构 DMG、Windows x64 安装程序和 Linux x64 桌面归档生成 `CLIENT-UPDATE-v1.json`；只接受与应用版本一致的稳定标签 `vX.Y.Z` 和不超过 512 MiB 的非空包。OpenSSL 3+ 对文件原始字节签名，64 字节签名以标准 Base64 保存为 `CLIENT-UPDATE-v1.json.sig`，验签通过后将两份文件的长度与摘要一并纳入 `RELEASE-MANIFEST.json`。
- 两项密钥均未配置时仍可发布常规安装包，不提供更新清单和签名；仅配置一项、密钥格式错误或不匹配、候选包夹带更新文件时中止签发。发布后审计在存在更新文件时要求完整的一对，使用独立配置的公钥验签，并比对公开资产摘要、字节数和版本。
- 首次启用或更换信任公钥需要通过可信渠道分发嵌入该公钥的客户端。清单签名不代替平台代码签名、系统安装权限或用户授权。
- 桌面端在启动后及前台运行期间检查稳定版本。配置公钥的构建可从「设置 → 关于与更新」验证并下载，或开启默认关闭的自动下载。在本地网络运行、启动或测速，或存在房间会话时，不会开始自动下载。下载后可打开目录，客户端不执行或静默安装其中的文件。
- Windows 尚无受信发行者签名，macOS 的临时签名不等于 Developer ID 和公证；Linux 桌面版发布归档而非系统安装包，Android 安装由系统确认。目前不要将以上平台的安装阶段标记为已自动化。

## 服务端发布产物（`server-vX.Y.Z`）

每次服务端发布默认提供：

- 原生 Linux 归档：`p2wlan-server-linux-amd64.tar.gz`、`p2wlan-server-linux-arm64.tar.gz` 及 `.sha256`；
- 源码构建包：`p2wlan-server-source.tar.gz` 及 `.sha256`（含 `server/`、Docker 安装脚本、Compose 模板与 `SERVER-SOURCE.json`）；
- 可选镜像资产（开启镜像发布时）：`SERVER-IMAGE.json`、`p2wlan-server-docker.tar.gz` 及 `.sha256`，对应带固定 `sha256:` 摘要的 GHCR 多架构镜像。

`bootstrap-server.sh` 根据安装方式与主机架构自动匹配最新的完整 `server-vX.Y.Z` 版本（可通过 `--version` 固定版本）；下载、解包与运行时校验均围绕选定版本的摘要执行。

## 发布后审计

客户端 Release 创建后，`Release Post-publish Audit` 会从 GitHub API 独立拉取标签指向的 commit、公开资产列表、`RELEASE-MANIFEST.json` 与文件摘要，确认公开发布产物与源码 SHA 一一对应并生成 `audit-report.json`。
