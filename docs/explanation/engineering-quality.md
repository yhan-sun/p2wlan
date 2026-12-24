# 工程质量与架构边界

本文说明 P2WLAN 代码库的设计原则、模块边界与质量门禁。

## 核心设计原则

### 单一状态所有者

每个核心运行事实只能由一个组件作为权威状态所有者：

- Control 的设备与房间权限状态；
- WireGuard 传输会话与密钥代际；
- Direct / Relay 当前活跃路径与转换状态；
- UDP socket 身份与生命周期；
- DPLPMTUD 路径 MTU 状态；
- 房间成员资格与本地发送授权。

跨异步边界（`await`、channel、后台任务或缓存）传递状态快照时，必须附带 generation / revision / session 等 fencing identity，并在实际执行写入、提交或状态迁移前重新校验，避免过期异步结果覆盖当前状态。

### 清晰的数据面阶段

业务包按路由、排队、加密、路径选择、发送与接收校验拆分职责。控制包与探测包可复用底层传输，但保持独立调度与重放/密钥边界，避免探测波动干扰业务密钥状态与重放窗口。

### 有界资源与可观测失败

所有长期运行的队列、缓存、重试与后台任务都必须具备明确的容量上限、超时或生命周期限制、取消路径以及可观测的失败/丢弃计数。禁止无上限排队或静默吞掉失败；对于交付结果不确定的操作采取 fail-closed 策略，避免同一密文在多路径间重复重放。

### 锁与错误边界

- 默认不持锁跨网络 I/O、休眠或无界 `await`；确因协议顺序需要持锁时，须有明确超时、说明与并发测试。
- 预期失败采用结构化错误或稳定 reason code，不依赖日志字符串反推状态机。
- 生产代码不因网络波动、远端状态、用户输入或正常生命周期竞争而 panic。

## 模块边界与 daemon 组织

Rust crate 用于隔离可复用协议与平台能力，daemon 子模块则围绕独立状态所有权与可测试决策逻辑拆分，避免出现纯搬运函数、循环依赖或共享内部锁：

- **标准 Rust 模块**：`udp/`、`transport/`、`dplpmtud/`、`network_outbound/`、`relay_runtime/`、`relay/` 等拥有独立模块作用域与单元测试；
- **`include!` 子模块**：`lib/daemon/`、`lib/direct_runtime/`、`peer/manager/` 保持「薄父模块 + 按职责拆分的子文件」，共享同一父级模块作用域。

在具体职责上：

- `dplpmtud/` 将尺寸换算、路径标识、wire 编解码与状态机（`state_machine.rs`）解耦，`runtime.rs` 仅管理工作协程与预算发布；
- `transport/` 集中管理会话轮换、密钥生命周期与加解密；
- `peer/path_observability.rs` 作为路径状态迁移与有界事件记录的唯一入口。

## 源码健康与质量门禁

`scripts/quality/check_code_health.py` 用于限制生产代码文件与函数的体积上限。对于既有模块相对 `main` 基线实行只能缩小、不能回弹的棘轮门禁：

```bash
python3 scripts/quality/check_code_health.py --base-ref main
```

精准运行指定场景的 Rust 测试时，使用 `scripts/quality/run_rust_tests.py`，按 Cargo 构建产物精确枚举测试目标：

```bash
python3 scripts/quality/run_rust_tests.py dplpmtud
python3 scripts/quality/run_rust_tests.py hard_hard_ --each
python3 scripts/quality/run_rust_tests.py hard_hard_ --package p2pnet-nat --each
```

工作区依赖审计、CI 必须门禁闭包检查与文档一致性校验分别由以下脚本保证：

- `scripts/quality/check_required_gates.py`
- `scripts/security/dependency_reports.py`
- `scripts/docs/verify_repository.py`

## 变更分类与 CI 分层

PR 使用 `scripts/quality/classify_changes.py` 依据 `scripts/quality/component_map.json` 计算检查计划，未知路径、分类规则自身变化与异常 diff 一律回退完整检查；纯文档 PR 仅执行始终运行的 Repository Policy（AGENTS 基础检查、仓库契约与安全策略扫描），纯 Flutter UI 变更仅触发 Repository Policy 与 Flutter Client（平台构建按检查计划裁剪），Go API 变更触发 CI Go、Self-hosted Server、Windows Server Candidate 与 Repository Policy，管理台变更触发 CI（Go 与 Admin UI）与 Repository Policy，工作流文件变更触发 Repository Policy 与 Workflow Lint。所有检查 owner 工作流的 PR 路径过滤由 `scripts/quality/render_pr_triggers.py` 从同一组件映射反向生成：规则顺序与 GitHub 过滤顺序对齐，跨规则例外用否定项恢复，未命中任何已知规则的回退路径不会命中忽略项，因此会触发全部检查 owner；Repository Policy Required 对账全部计划内检查，失败、跳过、缺失与 API 异常均阻断，不再由各专项 workflow 链式轮询其他 workflow；聚合任务仅在单个运行内对账，轮询时对未完成运行只读取元数据、完成运行缓存作业结果（30 秒间隔、最长 90 分钟），避免按工作流数放大 GitHub API 请求，并在已确定终态失败时立即结束等待。主分支推送使用非 PR 全量计划，主分支推送与发布候选保留完整门禁与全量矩阵。

重型矩阵在普通 PR 运行代表场景；主分支推送、夜间定时、发布候选以及受控 `CI Full Verification` 入口运行完整矩阵，由 `scripts/quality/ci_matrix_plan.py`（`--force-full`）或对应工作流矩阵表达式（`inputs.full_matrix`）决定。NAT 拓扑证据契约要求 direct 与全部五个 relay-blackhole 副本齐全且缺失即失败关闭，因此 NAT 拓扑在普通 PR 也保留全部五个 relay 副本（计划模式仍为 `pr`）；Business MTU、DPLPMTUD 运行时验收、OpenWrt 与 Rekey 的代表矩阵按各自 required 对账实际矩阵结果（DPLPMTUD 的完整 10 场景证据由独立 live_evidence 生成），不存在 NAT 式固定全量副本依赖。独立的 `ci-full.yml` 是唯一 `ci:full` 显式全量入口：只监听 `labeled`/`unlabeled`，常驻标签不会在后续 `synchronize`/`reopened` 上重复触发全量；只有 `labeled` 且标签为 `ci:full` 的显式请求进入 `request-guard`，按精确 PR head SHA 检查是否已有同一 SHA 的完整全量成功证据，已有则不再重复启动 5 个重型矩阵，失败/取消的旧尝试允许显式重新请求但无自动重试循环；guard 通过后才通过 `workflow_call` 调用 5 个重型工作流并传入 `full_matrix=true`。无关标签使用独立 concurrency group 不取消正在进行的全量验证，删除标签会取消旧的全量运行。未携带 `ci:full` 的无关标签触发的入口运行只会产生全部跳过的 caller 作业（没有 `<caller>/<job>` 具体矩阵作业），门禁将这类无实际调用证据的同一 SHA 运行作为警告保留在 detail 并忽略，不阻塞也不把有效完整矩阵成功变为 pending；真实调用过却被跳过或失败的必需矩阵作业仍按 skipped/failure 阻断；同 SHA 重复显式请求被 request-guard 去重时，只有该事件 run 具备 guard 成功、无 `<caller>/<job>` 调用作业且全部 caller 作业 skipped 的形状，并且同 SHA 存在完整全量成功证据时，才忽略该去重 run 的缺失并复用完整成功（detail 保留警告）；没有同 SHA 完整成功、真实缺失/失败/取消或实际调用作业 skipped 均不因去重放行。`Repository Policy` 监听 `labeled`/`unlabeled`/`ready_for_review`：显式 `labeled ci:full` 事件要求完整矩阵，其他事件只通过 `--plan-full-matrix-if-requested` 按同 SHA 受控入口证据判断是否存在显式全量请求，必须通过受控入口的完整矩阵作业证据（`<caller>/<concrete job>`）而非普通 owner 工作流或任意手动运行满足；旧 SHA 的证据不会用于新提交。普通 Draft PR 只执行 Repository Policy 基础检查与路径选择测试的轻量预检，外部必需 checks 对账推迟；转为 Ready（`ready_for_review`）后 new run 才按计划对账必需检查。聚合等待有界（普通 1800s、完整矩阵 3600s、20s 轮询、最多 3 次瞬时元数据错误），取消、缺失或持久基础设施/API 错误明确终止且不循环重跑，不触发未计划作业的空等。普通 PR 路径触发仍使用生成的精确 `paths-ignore`。首批 Draft 重型减量切片位于 `Flutter Client`：`pull_request.types` 显式加入 `ready_for_review`，Draft 只运行 plan、Analyze and Test 与（仅当命中平台检查/回退时的）`Draft deferral marker`，五个平台构建（Android/iOS/Linux/macOS/Windows）在 Draft 跳过；Ready 事件重新进入工作流并按 plan 正常补跑命中 Analyze and Test 与平台构建（同一 PR 的 Ready 新运行可取消仍在执行的 Draft 运行，因此不再按 Ready 事件跳过轻量分析，也不保留冗余 Ready marker）。门禁仅在该 run 带有成功的 `Draft deferral marker` 且 job 在显式平台允许清单时忽略 Draft skipped 状态并保留警告 detail；若没有同 SHA 其他通过证据，过滤后仍返回 MISSING 阻断，未带 marker、真实失败、取消或未证明 skipped 一律阻断；同 SHA 旧取消后新成功可放行，真实失败永不被新成功吞掉；main push、显式全量与 release 路径不受 Draft 条件影响。Draft deferral marker 无 checkout，显式用 job 级 defaults 将 `working-directory` 设为 `.`，避免继承工作流的 `apps/flutter_client` 目录导致 runner 启动失败；第二批 Draft 减量切片位于 `Package Test Builds`（`package_test` 是 workflow 级检查且含 `macOS arm64 test DMG`、`Android arm64 test APK` 两个具体构建 job）：`pull_request.types` 显式加入 `ready_for_review`，Draft 跳过两个重型打包任务，仅运行无 checkout 的 2 分钟 ubuntu-latest `Package Test Draft deferral marker`（用于可证明地标识 Draft deferral，避免以 skipped 冒充证据；Draft 执行 job 2→1）；Ready 按原路径重新执行两个打包任务并跳过 marker。门禁对 workflow 级检查只忽略同时满足“唯一 marker 成功 + 两个允许的具体构建 job 全部 completed/skipped + run 成功 + 无其他 job”的 Draft run，且若没有其他完整通过证据仍为 MISSING；partial failure、真实 skipped、未标记 skipped、marker 失败与旧 SHA 均阻断；同 SHA 旧 Draft 被并发取消后快速 Ready 的新成功可通过（旧取消保留审计）；main push、workflow_dispatch、显式全量与 release 证据不受影响。旧 PR 提交的过时排队/执行运行由受控默认分支定时清理工作流取消：仅在每次取消前重新确认 PR 仍开放、head 与扫描快照一致、run 仍活动且只属于同一 PR 旧 SHA 时取消，元数据变化或不明直接跳过，取消接口返回 409/422 时重新读取并仅在确认 run 已 completed 后记录为已失活，不删除历史运行，也不取消其他 PR、main push、release 或 schedule。工作流、发布、权限、矩阵与构建脚本改动会触发 Repository Policy 内的质量门禁、安全策略、自托管合同、DPLPMTUD 证据、移动/Windows 生命周期聚合与发布脚本消费者契约测试，并由 Workflow Lint 执行 actionlint。Rust fmt/clippy/工作区测试由 CI 统一执行，Go vet 与 `go test -race` 由 CI Go 检查统一执行，Flutter analyze/基础测试由 Flutter Client 主任务执行，其他工作流只保留平台或生命周期专属验证。

## 变更与测试分层

涉及连接、并发或数据面的变更应明确状态所有者、fencing identity、资源上界以及故障退化路径，并按如下层次补充验证：

- **单元测试**：覆盖纯逻辑、边界条件与状态机迁移；
- **集成与确定性仿真测试**：覆盖生命周期、rekey、route、room 与 NAT-sim 场景，优先采用显式事件与超时控制，避免靠盲等 `sleep` 碰运气；
- **实机与公网验收**：涉及真实 TUN、Windows 服务/UAC、移动端或真实公网 NAT 的改动，明确区分本地单测与真实环境验证范围，不在未实测时声明真机通过。
