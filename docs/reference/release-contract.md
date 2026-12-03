# 发布契约

## 源码到产物的可追溯链

每个正式版本都必须绑定唯一的源码 commit SHA：

```text
源码 SHA → 必需 CI 门禁 → 候选产物与元数据 → 签名 → 摘要清单 → Release → 发布后审计
```

- 客户端版本标签 `vX.Y.Z` 必须指向已经合并进 `main` 的提交，且同 SHA 下的必需 CI 门禁全部通过。
- daemon、服务端与客户端产物内嵌版本、源码 commit、架构与构建标识，可通过 `--version`、诊断接口或构建信息查看。
- 客户端（`vX.Y.Z`）与服务端（`server-vX.Y.Z`）各自独立发版与核对版本身份。

## 客户端发布产物

- 各平台发布任务产出安装包或归档，并写入包含文件名、源码 SHA、tag、平台、架构和 SHA-256 的元数据；汇总任务核验一致后生成 `RELEASE-MANIFEST.json` 并发布。
- 自 `v0.1.170` 起，客户端 manifest（schema 3）同步包含 OpenWrt 24.10 IPK 与 25.12 APK 的全架构原生包。
- Android 正式签名与凭据只在受保护的发布环境中生效。

## 服务端发布产物（`server-vX.Y.Z`）

每次服务端发布默认提供：

- 原生 Linux 归档：`p2wlan-server-linux-amd64.tar.gz`、`p2wlan-server-linux-arm64.tar.gz` 及 `.sha256`；
- 源码构建包：`p2wlan-server-source.tar.gz` 及 `.sha256`（含 `server/`、Docker 安装脚本、Compose 模板与 `SERVER-SOURCE.json`）；
- 可选镜像资产（开启镜像发布时）：`SERVER-IMAGE.json`、`p2wlan-server-docker.tar.gz` 及 `.sha256`，对应带固定 `sha256:` 摘要的 GHCR 多架构镜像。

`bootstrap-server.sh` 根据安装方式与主机架构自动匹配最新的完整 `server-vX.Y.Z` 版本（可通过 `--version` 固定版本）；下载、解包与运行时校验均围绕选定版本的摘要执行。

## 发布后审计

客户端 Release 创建后，`Release Post-publish Audit` 会从 GitHub API 独立拉取标签指向的 commit、公开资产列表、`RELEASE-MANIFEST.json` 与文件摘要，确认公开发布产物与源码 SHA 一一对应并生成 `audit-report.json`。
