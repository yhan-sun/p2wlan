# 发布契约

## 源码到产物的可追溯链

每个正式版本都必须绑定唯一的源码 commit SHA：

```text
源码 SHA → 必需 CI 门禁 → 候选产物与元数据 → 签名 → 摘要清单 → Release → 发布后审计
```

- 客户端版本标签 `vX.Y.Z` 必须指向已经合并进 `main` 的提交，且同 SHA 下的必需 CI 门禁全部通过。
- 发布门禁与 PR 门禁共用 `scripts/quality/check_required_gates.py` 的判定规则，但发布候选采用严格模式：只接受精确匹配发布 SHA、事件为 `push` 且 `head_branch` 明确等于 `main` 的权威运行（缺失、空值、前后空白、非字符串或其他分支均拒绝，API 元数据缺字段/空值直接 fail-closed），并按每个运行明确选定的 `run_attempt` 核验 18 个必需工作流的全部具体组件与矩阵作业（`RELEASE_REQUIRED_JOBS`）。普通 PR 的 `pull_request` 运行、裁剪后的计划成功、手动或定时运行、部分矩阵、跳过的必需组件、缺失作业、重复作业、过期成功记录或不完整 API 响应都不能替代完整发布证据；仅合法的辅助/条件不适用作业（例如 NAT 的定时 fail-closed 探针）可以跳过，但工作流整体结论仍须 success。失败、缺失、未验证跳过、重复作业与 API 异常一律阻断；历史取消运行保留在记录中，但同 SHA 已完成且无冲突失败的完整权威成功可以放行，并在结果中列出被保留的取消记录。
- 18 个发布必需工作流的 `main` push 触发不设路径过滤，文档、UI、Go、Rust、版本号或发布配置变更均会触发全部完整门禁与矩阵，确保任意 main 提交都具备可核验的同 SHA 完整证据；发布演练仅在合成证据上验证闭包，不创建标签或发布。长期若要降低每次 main 提交都运行全部矩阵的成本，应新增专用、受控、绑定精确 SHA 的候选验证入口并单独复审；普通 `workflow_dispatch` 或任意手动运行不能被当作发布证据。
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

## 可选分发镜像

`Distribution Mirror` 是独立的手动工作流，不是正常发布的必需步骤。管理员需先准备仓库专用的 R2 桶及公开下载域名，创建受保护的 Actions 环境 `distribution-mirror`（限制 main 分支及审阅者），并配置：

- 环境变量 `P2WLAN_R2_ACCOUNT_ID`、`P2WLAN_R2_BUCKET`；
- 环境 Secrets `P2WLAN_R2_ACCESS_KEY_ID`、`P2WLAN_R2_SECRET_ACCESS_KEY`（仅授权该桶）。

在仓库根目录，由管理员一次性创建专用索引 Release（不设置为 Latest）：

```bash
gh release create distribution-index-v1 --latest=false --title 'Distribution Index' --notes 'Canonical mirror digest index'
```

每个新版本均须单独手动触发同步：对象资产使用 Distribution Mirror，预构建服务端镜像使用 Sync fixed server image。例行签名刷新不会复制新版本的二进制或镜像，原发布成功不等于国内镜像已同步。

手动运行 Distribution Mirror，指定已经正式发布的固定版本（客户端或服务端）。默认只准备并核对发布产物，不上传；显式选择 publish 后才同步。每个被复制的资产都必须具有 GitHub API 原始 SHA-256 与准确字节数；已有同名包的校验文件也必须与包摘要一致。缺少校验元数据的安装方式不会加入镜像索引。同步过程不修改原发布包、原镜像摘要或客户端更新签名，不依赖镜像服务完成日常发版。

可信索引由 GitHub 正式 Release 提供（`releases/download/distribution-index-v1/distribution-index.json`）。未经签名的 R2 `distribution-index.json` 仅供查阅，不是独立信任根。R2 资产相对路径为 `releases/download/<tag>/<name>`。未经签名的 GitHub 原始索引可能列出尚未同步的正常 GitHub 版本；签名镜像索引则只列出已验证同步的版本和资产。客户端或部署者须从 GitHub 可信来源核对文件完整 SHA-256 后再使用镜像字节，镜像站不能同时提供数据和其唯一校验依据。镜像不会将现有未签名服务端归档转换为签名归档。

索引的 `bootstrap` 记录固定 Git 源码提交、版本化 R2 对象路径、字节数和 SHA-256。若从镜像下载 bootstrap 脚本，请先从独立可信来源取得对应索引并核对文件摘要再运行，禁止未经验证直接以 root 执行镜像域名返回的脚本。


### 独立分发索引签名

需启用脱离 GitHub 获得可信索引时，可另外配置一对独立 Ed25519 密钥：

- `distribution-mirror` 环境变量 `P2WLAN_DISTRIBUTION_PUBLIC_KEY`：32 字节原始公钥，以单行标准 Base64 表示；
- 同环境 Secret `P2WLAN_DISTRIBUTION_SIGNING_PRIVATE_KEY`：未加密 PKCS#8 PEM 私钥，以单行标准 Base64 表示。

不得复用客户端更新密钥。选择 publish 和 sign_index 后，工作流用 OpenSSL 对索引原始字节签名、核对密钥匹配并验签，再将标准 Base64 的 64 字节签名写为 `distribution-index.json.sig`。同时发布单对象 `distribution-index.signed.json`（schema 1，含原始索引字节的 Base64 `payload` 与签名 `signature`），到 R2 和 GitHub 专用索引 Release。签名安装器只验证单对象，以免跨两份文件的更新竞争误判。索引 `generated_at` 为 UTC 时间，签名时拒绝超过 24 小时或超前 5 分钟的阶段索引。启用签名后，应持续刷新索引，不应以未签名版本替换；已配置公钥但未选择 sign_index 的发布会拒绝执行。独立公钥必须经可信渠道预先交付，不能用镜像传回的公钥自行建立信任。旧版分离文件供人工核对；签名单对象可独立验证，若发布期间 GitHub 对象暂不可用或 R2 缓存过期，验证不通过不能继续使用该索引。应对索引和签名对象设置不缓存。无密钥配置仍支持常规的 GitHub 原始索引发布。

R2 自定义域名应对 `/distribution-index.json`、`/distribution-index.json.sig` 和 `/distribution-index.signed.json` 禁用边缘缓存；旧的有效签名在限定时效内仍可能重放。启用签名的部署者须在 24 小时有效期内重新发布索引，不能用过期索引或同镜像无签名清单续期。


### 低流量自动刷新

完成一次手动签名同步、验证 GitHub 的正式签名 envelope 后，再将仓库 Actions 变量 `P2WLAN_DISTRIBUTION_REFRESH_ENABLED` 设置为 `true`。创建仅允许 main 的独立受保护环境 `distribution-index-refresh`，赋予与手动发布相同的分发公钥、签名私钥及 R2 桶变量、受限凭据；自动刷新环境不应设置每次必须人工批准的审阅要求，否则无法保证索引持续有效。没有明确启用仓库变量时，定时任务不执行发布操作。

首次手动签发只包含本次验证并同步的固定版本；后续手动同步合并以前已镜像版本和本次已验证版本，再按安装方式分别保留最近五个兼容版本。即使 GitHub 发布了新版本，或给现有标签新增安装方式，签名索引也不会将它自动标为已镜像；需要完成对应手动同步。

工作流每 6 小时刷新索引，只逐个读取以前镜像版本的 GitHub 原始资产元数据及小型历史签名索引，并对镜像桶中的相应对象执行限并发的 HEAD，核对长度与已记录 SHA-256 元数据。不重新下载、复制大型安装包，不更改已分发 bootstrap 的内容与版本。之前已签发的索引必须存在且通过固定公钥验签，即使它已经过期也仅能用于连续性核对（不能用于安装）。以前已镜像且仍保留在索引的标签或对象缺失、同名旧资产大小或摘要变化时，刷新停止，不会把未知状态当作可用。离开最近版本窗口的旧发布不永久阻塞刷新；这不是全历史不可变账本。HEAD 只能证明对象当时存在且元数据匹配，不能持续保证可达性或替代安装时对原始包字节的 SHA-256 校验。

更换签名密钥是独立的信任迁移：现有 envelope 不可直接用新公钥验证，自动刷新会停止。需在可信渠道留存并核验旧索引，独立向用户发布新公钥，明确迁移并重新人工签发初始可信索引，完成后才能重新启用刷新。不要简单删除旧 envelope 以掩盖同版本资产变化。

版本化发布包和 bootstrap 对象通过 R2 S3 API 的 `If-None-Match: *` 原子条件创建，不进行覆盖式同步。重复同步时只接受长度和已记录 SHA-256 元数据完全一致的现有对象；冲突、缺少元数据、无法确认写入结果或客户端不支持条件请求时中止，保留旧对象。管理员仍能通过其他受授权工具修改对象，因此这不是存储级 WORM 保证；下载方始终核验独立可信索引的 SHA-256。
