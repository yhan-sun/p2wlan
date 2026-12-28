# 升级与恢复

## 升级

服务端升级建议使用官方发布流程提供的工具，保留原有环境变量配置、TLS 证书与 SQLite 数据库：

- **原生 systemd 部署**：使用 `p2wlan-server update` 或随新版本归档重新运行安装脚本；
- **Docker 部署**：在部署目录下重新执行对应版本的安装/引导命令，脚本会保留 `.env` 与持久化 `data/`、`config/`，并提前对数据库做一致性快照。

升级前建议先记录当前客户端与服务端版本号、提交号及归档校验值，升级完成后执行服务健康检查：

```bash
sudo p2wlan-server check --service all
sudo p2wlan-server doctor --service all
```

升级只会重启升级前处于活动状态的服务，原本停止的服务保持停止；需要启动时显式运行 `p2wlan-server start --service control|relay|all`。Control 重启期间既有已登记的设备与登录凭据保持有效，控制通道恢复后客户端会自动重连；若升级过程中管理台出现静态资源哈希变化，页面会在需要时刷新恢复或提示重新载入。若升级启动或健康检查未通过，安装器会停止本次涉及的原活动服务并保留升级前快照，失败详情中会给出 `.upgrade-*` 临时快照目录路径：若数据库 schema 未变化，会恢复旧发布版本并仅重启原本活动的服务；若数据库 schema 已变化，则不会覆盖或自动回退数据库，而是保留升级后的数据库、写入 `.recovery-required` 并停止相关服务，需先按“恢复”流程验证并恢复升级前的数据库快照，再执行回滚。

账号状态（`users.status`、`users.auth_epoch`）、管理员操作日志（`admin_audit_log`）和已签发 Relay Ticket 记录（`issued_relay_tickets`）随 SQLite 持久化，升级或重启不会把已撤销的凭据重新放行。升级前存在的账号迁移为 `active` 且 epoch 为 0，升级前签发且未携带 `auth_epoch` 的正常账号 JWT 仍可使用，直到该账号首次被禁用、恢复或封禁；操作日志会回填既有注册审批记录。备份和恢复保留这些数据；回滚到不识别这些新表/列的旧版本前，必须先恢复升级前的数据库快照。

## 备份

`p2wlan-server backup` 会使用内置的 `p2wlan-db` 生成一致性的 SQLite 快照，不会在数据库写入期间直接拷贝运行中的主库与 WAL 文件。需要连同包含密钥的配置一起备份时，可配合独立的 `age` 公钥加密（私钥务必离线保管）：

```bash
sudo p2wlan-server backup --include-config --age-recipient age1example
```

## 恢复

恢复前确保新环境与待恢复数据匹配；`p2wlan-server restore` 会校验备份摘要与 SQLite 完整性，停止运行中的服务并自动留存恢复前快照后再写入数据：

```bash
sudo p2wlan-server restore --backup /var/lib/p2wlan/backups/p2wlan-YYYYMMDDTHHMMSSZ
```

若备份中包含加密配置文件，补充指定离线保存的私钥文件：

```bash
sudo p2wlan-server restore \
  --backup /var/lib/p2wlan/backups/p2wlan-YYYYMMDDTHHMMSSZ \
  --age-identity /secure/recovery-key.txt
```

恢复完成且服务健康检查通过后，建议再核对客户端登录、房间连通与业务互访是否正常。

## 回滚

切换到已保留的历史发布目录并检查服务健康状态：

```bash
sudo p2wlan-server rollback --version server-vX.Y.Z
sudo p2wlan-server check --service all
```

若新版本已迁移或修改过数据库 schema，请同时配合回滚前的数据库快照一并恢复，避免旧版本无法读取新数据结构。启用按账号分配个人虚拟 IP 后，不同账号可以复用 IP；回退到要求全服地址唯一的版本时，必须先恢复升级前的数据库快照。
