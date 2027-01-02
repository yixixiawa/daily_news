# daily_news P9 工程质量整改方案（P9.0–P9.6）

> 文档性质：生产执行链、数据可靠性、安全边界、响应式 UI 与工程验收整改计划  
> 目标仓库：`yixixiawa/daily_news`  
> 适用范围：Flutter 客户端、Dart 服务层、SQLite、本地任务队列与 UI  
> 基线提交：`ea423cf6e0e08475b8466ef12359e6563799ebc6`（2027-01-02）  
> 状态：待实施；本文件是整改计划，不代表下列问题已修复  
> 与既有计划的关系：承接 `MD/fixmove/architecture_roadmap_P3.1-P8.md`，不替代、不回写 P3.1–P8 方案

---

## 0. 执行摘要

P3.1–P8 已建立任务队列、Agent 搜索、文章采集、分类、事件聚合和维护能力，但静态核对发现：**有架构实现不等于生产应用已经使用该架构**。当前优先问题不是继续增加搜索能力，而是确认生产路径真正经过统一队列，并确保任务能取消、能恢复、数据能完整恢复、UI 在真实设备尺寸下可用。

本次 P9 聚焦七个阶段：

| 顺序 | 阶段 | 目标 | 优先级 |
|---|---|---|---|
| 1 | P9.0 | 生产依赖组装与统一任务入口 | P0 |
| 2 | P9.1 | 任务生命周期、取消、超时、重试与恢复 | P0 |
| 3 | P9.2 | 数据库迁移镜像、备份恢复与数据保留 | P0/P1 |
| 4 | P9.3 | SSRF、外部内容、Prompt Injection 与凭据安全验收 | P1 |
| 5 | P9.4 | 响应式布局基础设施与全局导航适配 | P1 |
| 6 | P9.5 | 页面级交互、状态保持和信息密度整改 | P1 |
| 7 | P9.6 | 性能、可观测性、自动化与发布门禁 | P1 |

**实施原则：严格按顺序推进，每次只执行一个阶段或子阶段。** P9.0 未通过前，不开始 P9.1 的大范围生命周期重构；P9.0–P9.3 未通过前，不以 UI 改版掩盖后台执行链问题。

### 0.1 本次核对发现的高风险项

以下是基于基线提交的代码审查发现，实施前仍须对最新主分支复核：

1. `main.dart` 的生产 Provider 组装没有注入统一 `TaskOrchestrator`；`CollectionState._trackTask()` 在 queue 缺失时直接执行原操作，生产路径可能绕过队列。
2. `QueueSchedulingBridge` 虽存在，但未确认已由生产 Composition Root 创建并持有；其处理器注册未覆盖 `agentSearchBatch`。
3. `AgentTaskState.startSearch()` 直接调用 `AgentOrchestrator.run()`，存在绕过统一任务入口的路径。
4. `AgentTaskState._orchestrator` getter 可能重复创建实例，启动和取消可能使用不同实例，导致取消 Token 不匹配。
5. `TaskExecutor` 使用 `Future.timeout()` 不代表底层 Future 或网络请求已经停止；超时后重试可能与旧任务并行。
6. Agent 历史批次 UI 的 Worker 明细加载依赖可选 Repository；正常构造入口未传入时，加载会直接返回。
7. 备份导入使用 replace 写入，但未删除备份不存在的旧数据，语义更接近合并导入而非完整恢复；导出也需要一致性快照保证。
8. 运行时迁移版本为 v14，而 `db/migrations.sql` 仅同步到 v10，存在结构镜像漂移。
9. UI 存在固定宽度、有限断点、Tab 切换销毁子树、字体缩放覆盖不足和页面内容密度问题。
10. 安全策略已有实现，但仍需用真实 HTTP 边界测试验证实际请求路径，而不能只测试 URL Validator。

---

## 1. 全局实施规则与模块边界

### 1.1 依赖方向

允许：

- Screen → State / ViewModel。
- State / ViewModel → Application Facade / Task API。
- Application Facade → TaskOrchestrator / Domain Service。
- TaskOrchestrator → TaskQueue / TaskExecutor / Repository。
- Domain Service → Repository / 安全受控的外部 Provider。
- Repository → SQLite。

禁止：

- Screen 直接调用 Dio、LLM SDK、SearchProvider 或拼 SQL。
- Provider 自己创建互不共享的队列、Orchestrator 或网络客户端。
- Agent Worker 直接写 `raw_articles`。
- Collection、Subscription Scheduler、Agent 各自维护一套任务生命周期。
- Repository 反向依赖 UI / Provider。
- 安全检查失败后回退到裸 Dio 或放行请求。
- 为了消除测试失败而删除已有功能或静默吞异常。

### 1.2 核心模块职责

| 模块 | 唯一职责 | 不负责 |
|---|---|---|
| App Composition Root | 创建并持有应用级单例依赖，定义 dispose 顺序 | 业务规则 |
| Task Application API | 接收用户/调度命令，转换为任务请求 | 页面布局、HTTP 实现 |
| TaskOrchestrator | 任务登记、路由、状态协调、恢复协调 | 新闻解析 |
| TaskQueue / Executor | 有界并发、调度、执行、超时、重试、取消 | Agent 搜索策略 |
| AgentOrchestrator | 生成批次、分配 Worker、汇总部分成功 | 绕过队列自行管理顶层任务 |
| CollectionService | 采集来源、下载解析和文章持久化 | 页面任务状态 |
| SubscriptionScheduler | 发现到期订阅并投递命令 | 直接执行采集 |
| Repository | SQL、事务、分页、映射 | 业务编排 |
| MaintenanceService | 备份、恢复、清理、数据保留 | UI 直接操作数据库 |
| Responsive System | 断点、内容约束、导航布局和适配 Token | 各页面私有硬编码断点 |
| Screen State | 页面筛选、分页、滚动和交互状态 | 业务服务实现 |

### 1.3 目录和文件修改规则

本文中的路径基于 `ea423cf` 审查结果。每个阶段开始时，Agent 必须先检查文件是否仍存在、类名和职责是否变化；若已有等价实现，优先扩展，不得重复创建同名职责。

- 标注“新增”的文件仅在确认不存在且确有职责缺口时创建。
- 标注“核对/可能修改”的文件不代表必须改动。
- 不得为了符合目录示例进行大规模搬迁。
- 不得修改已发布的历史迁移；只允许追加新迁移。
- 每个阶段结束时更新 `MD/repair_process_log.md`（若仓库现有日志路径已变化，以实际文件为准）。

---

## 2. P9.0：生产依赖组装与统一任务入口

<badge>阻塞后续阶段的 P0</badge>

### 2.1 目标

让生产应用中所有顶层任务都经过**同一个应用级 TaskOrchestrator / TaskQueue 实例**。不能只证明 TaskQueue 单测通过，必须证明用户从真实页面发起的采集、订阅调度和 Agent 搜索都进入同一任务系统。

### 2.2 当前风险

- `lib/main.dart` 当前 Provider 组装未见 `TaskOrchestrator` 注入。
- `lib/providers/collection_state.dart` 的 queue 缺失分支直接执行 `action()`，形成静默绕过。
- `lib/services/scheduling/queue_scheduling_bridge.dart` 未确认由生产入口创建和持有。
- Bridge 的任务处理器未覆盖 Agent 搜索批次。
- `lib/providers/agent_task_state.dart` 直接启动 AgentOrchestrator，绕过统一队列。

### 2.3 模块边界

**Composition Root**
- 唯一负责创建 Database、Repositories、Security Services、Budget Services、TaskQueue、TaskExecutor、TaskOrchestrator、QueueSchedulingBridge、AgentOrchestrator 和 Application Facades。
- 定义单例生命周期和关闭顺序。
- 不允许页面或 Provider 自己 new 顶层任务基础设施。

**Task Application API**
- 对 UI 暴露 `submitCollection`、`submitSubscriptionRun`、`submitAgentSearchBatch`、`cancelTask`、`retryTask` 等命令。
- 返回 taskId / batchId，不向 UI 暴露执行器内部细节。

**QueueSchedulingBridge**
- 仅负责将调度器到期事件转换成任务队列请求。
- 不直接执行采集逻辑。
- 所有 TaskType 必须有处理器注册和未知类型失败策略。

**AgentTaskState / CollectionState**
- 只负责展示状态和发出命令。
- 不持有第二套 Orchestrator / Queue。
- queue 未注入必须 fail-fast 并暴露配置错误，不得静默直接执行。

### 2.4 预计修改文件

| 文件 | 修改要求 |
|---|---|
| `lib/main.dart` | 建立应用级依赖组装入口；Provider 注入同一实例 |
| `lib/providers/collection_state.dart` | 删除 queue=null 时直接执行的生产回退；改为提交任务 API |
| `lib/providers/agent_task_state.dart` | 搜索、取消、重试统一经 Task Application API |
| `lib/services/scheduling/queue_scheduling_bridge.dart` | 注册全部实际 TaskType，补 Agent batch 路由 |
| `lib/services/task/task_orchestrator.dart` | 检查并完善统一提交接口与 TaskType 路由 |
| `lib/services/task/task_queue.dart` | 仅按生产组装需要补接口，不在本阶段重写队列 |
| `lib/services/agents/agent_orchestrator.dart` | 改为执行批次内部工作，不承担绕过队列的顶层入口 |
| `test/**` | 新增 Composition Root、生产路由和真实 Provider 流程测试 |

如需新增，可考虑 `lib/app/app_dependencies.dart` 或 `lib/app/app_composition_root.dart`；必须先确认当前项目结构，不要同时创建两套入口。

### 2.5 实施顺序

1. 对照 `main.dart`、Provider、TaskQueue、Bridge、Scheduler 和 Agent 入口绘制当前实际调用图。
2. 确认每个 TaskType 的请求模型、处理器、Repository 状态写入和错误映射。
3. 创建单一 Composition Root，集中创建并持有依赖。
4. 在 Provider 层注入应用级 Task API，移除直接执行回退。
5. 普通采集入口接入统一队列。
6. SubscriptionScheduler 只认领时间槽并投递任务。
7. Agent 搜索批次接入队列；Worker 子任务仍由 AgentOrchestrator 在批次内部受控调度。
8. 应用启动时初始化依赖、执行任务恢复检查，再开放任务入口。
9. 编写生产路径集成测试并检查全仓是否仍有绕过调用。

### 2.6 禁止事项

- 不允许用静态全局变量临时保存 Queue。
- 不允许让每个 Provider 创建一个 TaskQueue。
- 不允许保留 queue 缺失时的直接执行路径。
- 不允许把 Worker 内部并发与顶层任务并发混为一层。
- 不允许在页面 dispose 时关闭应用级 Queue。

### 2.7 验收标准

- [ ] 应用生产入口只创建一个 TaskQueue、TaskExecutor 和 TaskOrchestrator。
- [ ] 手动采集、订阅调度、Agent 搜索批次均进入同一任务持久化表和队列。
- [ ] 所有任务类型均有明确处理器；未知类型明确失败，不静默忽略。
- [ ] 全仓搜索证明生产代码不再通过 queue-null 分支绕过队列。
- [ ] Agent 搜索 UI 发起的任务能在任务中心看到 taskId、状态和错误。
- [ ] 关闭某个页面不会销毁其他页面正在使用的任务系统。
- [ ] 冷启动时能识别并处理遗留任务。
- [ ] 集成测试从 Provider/UI 命令发起任务，断言 Repository 中产生对应记录且执行器被调用。
- [ ] `flutter analyze` 与相关测试通过。

**阶段出口：** 只有生产入口的端到端测试证明三类任务共享同一队列，P9.0 才算完成。

---

## 3. P9.1：任务生命周期、取消、超时、重试与恢复

<badge>阻塞可靠运行的 P0</badge>

### 3.1 目标

建立可验证的任务状态机。任务显示为 cancelled 或 timeout 时，底层操作必须有明确停止/仍在执行的语义；重试不得和旧执行无控制地并发。

### 3.2 重点问题

- `AgentTaskState._orchestrator` getter 可能重复创建 Orchestrator，导致启动和取消拿到不同实例。
- `Future.timeout()` 只让等待 Future 超时返回，不自动终止底层 Future。
- 任务 Repository 的部分 `upsert()` 调用没有 await，可能出现持久化竞争。
- 队列缺少完整 close/drain 生命周期契约。
- interrupted 状态被识别不等于任务已经恢复执行。
- 取消 Token 若只在请求前后检查，不能保证停止已发出的 HTTP 请求。

### 3.3 模块边界

**TaskCancellation**
- 统一取消 Token、取消原因和取消传播。
- Token 必须向执行器、Agent Worker、HTTP 客户端和可取消子任务传递。

**TaskExecutor**
- 负责状态转换、超时策略、错误分类和执行尝试。
- 必须区分“超时已触发”“取消已请求”“底层执行已确认停止”。
- 对不支持强制取消的外部调用，必须记录为取消请求中/执行结果未知，不能伪报已停止。

**TaskQueue**
- 负责运行槽、等待队列、优先级、公平性、close/drain。
- 所有状态持久化写入必须 await，异常必须进入可观测错误路径。

**TaskRecoveryService**
- 根据任务类型和持久化阶段决定恢复、重试、标记需人工处理或终止。
- 不得无条件重放所有 running 任务。

**AgentOrchestrator**
- 同一个批次生命周期使用同一个实例；实例通过 Composition Root 注入或缓存 Future。
- 启动、取消、恢复、查询使用同一实例和 Token 注册表。

### 3.4 预计修改文件

| 文件 | 修改要求 |
|---|---|
| `lib/providers/agent_task_state.dart` | 缓存唯一 Orchestrator/Future；取消与启动复用同一实例 |
| `lib/services/task/task_executor.dart` | 超时后取消传播；区分执行停止状态；避免 timeout 后盲目并发重试 |
| `lib/services/task/task_queue.dart` | await 状态持久化；实现 close/drain/dispose 契约；恢复调度 |
| `lib/services/task/task_cancellation.dart` 或现有 Token 文件 | 定义取消原因、传播和确认语义 |
| `lib/services/task/task_recovery_service.dart` | 实现按任务类型恢复策略与幂等重入 |
| `lib/services/agents/agent_orchestrator.dart` | 统一实例生命周期、批次取消与 Worker 取消 |
| `lib/services/collectors/collector_interface.dart` | 支持将取消信号传入真实 HTTP 请求 |
| `lib/services/security/secure_http_client.dart` 或实际 HTTP 客户端文件 | 将 Token 映射为 Dio CancelToken / 请求取消 |
| `lib/services/repositories/task_repository.dart`（以实际路径为准） | 任务状态和执行尝试原子/有序持久化 |
| `test/services/task/**`、`test/services/agents/**` | 状态机、取消、超时、重试、恢复测试 |

### 3.5 状态机要求

至少明确以下状态及合法迁移：

```text
queued -> running -> succeeded
                  -> partial_success
                  -> failed
                  -> cancel_requested -> cancelled
                  -> timeout_requested -> timed_out / failed
                  -> interrupted

interrupted -> queued (仅可安全恢复的任务)
interrupted -> needs_review (不可安全自动重放)
failed -> queued (显式重试且满足重试策略)
```

具体枚举需兼容现有数据库字段，不可直接改名导致旧数据无法读取。必要时新增字段/状态映射，只能追加迁移。

### 3.6 超时和重试规则

1. 每个任务定义业务幂等键；每次执行尝试有独立 attemptId。
2. 超时触发后先发出取消信号，再等待底层操作取消确认或进入“结果未知”状态。
3. 对 HTTP 请求使用真实 Dio CancelToken 或等价取消能力。
4. 对不支持取消的调用，不允许立刻启动可能重复写入的重试；先检查幂等键和业务结果。
5. 写入数据库使用唯一约束、事务或 upsert 保障幂等。
6. 安全拒绝、参数错误、预算耗尽、用户取消不自动重试。
7. 429、网络临时错误、服务端错误按分类退避；最大次数和最大总耗时均受硬上限约束。
8. 任务状态和 attempt 记录的先后顺序必须可证明，不能依赖未 await 的写入。

### 3.7 关闭与恢复

- `close()`：拒绝新任务，明确是否取消正在执行任务。
- `drain()`：等待可完成任务排空，必须支持最大等待时长。
- `dispose()`：释放 Timer、Stream、订阅和客户端资源。
- 应用退出不保证后台任务继续运行；文档必须明确 Flutter 平台生命周期边界。
- 恢复策略按 TaskType 注册，不允许通用盲目重放。
- 任务进入 running 前应持久化阶段/执行尝试；关键阶段结束后更新 checkpoint。

### 3.8 验收标准

- [ ] 启动任务与取消任务使用同一 Orchestrator 实例。
- [ ] 取消一个 Worker 不会误取消其他 Worker 或其他批次。
- [ ] 取消在途 HTTP 请求后，Mock Server 能观察到连接取消/请求中止（按底层客户端能力定义可验证标准）。
- [ ] 超时后不会在旧执行仍可能写入时盲目并发重试。
- [ ] 重复提交同一幂等键不会生成重复文章、批次或预算扣减。
- [ ] 所有任务状态写入均 await，异常可观测。
- [ ] 进程重启后 queued / running / interrupted 任务按任务类型恢复或转入 needs_review。
- [ ] close、drain、dispose 均有确定行为和测试。
- [ ] 成功、部分成功、失败、取消、超时、中断、重试均有状态机测试。

**阶段出口：** 必须用可控 Mock HTTP 与真实 SQLite 集成测试证明取消和重试不会造成重复副作用。

---

## 4. P9.2：数据库一致性、备份恢复与数据保留

### 4.1 目标

保证升级、导出、恢复和清理操作不会静默丢失用户数据；区分“合并导入”和“完整恢复”。

### 4.2 当前问题

- `db_migrations.dart` 当前版本为 v14，而 `db/migrations.sql` 仅同步到 v10。
- `importBackupJson()` 采用 replace 写入但不清理备份中不存在的旧记录，不能称为完整覆盖恢复。
- `exportBackupJson()` 逐表读取，缺少显式一致性快照；导出时并发写入可能产生跨表不一致。
- 数据保留期限和“用户资产 vs 可再生数据”边界不清晰。

### 4.3 模块边界

**Migration**
- `db_migrations.dart` 是运行时迁移事实源。
- `db/migrations.sql` 是可审阅的镜像/文档，必须通过自动校验防止漂移。
- 历史迁移不可修改。

**Backup Export**
- 负责 schema 元信息、事务一致性快照、校验和、版本标记。
- 不负责恢复时的覆盖策略。

**Backup Import / Restore**
- 明确提供 merge import 和 full restore 两种操作。
- Full restore 必须有预备份、事务、外键顺序和失败回滚。
- 恢复前校验格式、版本、checksum 和表结构。

**Retention**
- 定义每类数据保留策略；用户手工数据、订阅、分类偏好、收藏等默认视为用户资产。
- 清理任务必须避开正在执行的任务和被引用的数据。

### 4.4 预计修改文件

| 文件 | 修改要求 |
|---|---|
| `lib/services/maintenance/data_maintenance_service.dart` | 拆分 merge/full restore；一致性导出；失败回滚 |
| `lib/services/db_migrations.dart` | 暴露可用于镜像校验的迁移元信息；不改写历史迁移 |
| `db/migrations.sql` | 补齐 v11–v14 镜像内容并注明版本 |
| `lib/services/repositories/**` | 按需补齐事务、批量删除、关系校验和分页接口 |
| `lib/services/maintenance/**` | 新增 BackupManifest / RestoreValidator / RetentionPolicy（仅在缺失时） |
| `test/db_migration_*.dart` | 空库升级、旧库升级、镜像一致性测试 |
| `test/services/maintenance/**` | 导出、合并导入、完整恢复、损坏备份和回滚测试 |

### 4.5 备份格式最低要求

备份文件至少包含：

- `schemaVersion`
- `appVersion`
- `exportedAt`（UTC）
- `formatVersion`
- `checksum`
- `tables` 或受控的数据段
- 可选的导出范围与统计信息

checksum 必须覆盖规范化后的实际数据内容，验证算法和编码方式需写入格式规范。不得只校验文件名或元信息。

### 4.6 恢复语义

**Merge Import**
- 保留现有未出现在备份中的数据。
- 冲突策略明确（replace / ignore / user choice），不伪装为完整恢复。
- 导入报告说明新增、更新、跳过、冲突数量。

**Full Restore**
1. 验证备份完整性、schemaVersion 和兼容性。
2. 自动创建当前数据库预备份。
3. 暂停会写数据库的后台任务，并等待安全边界。
4. 在事务或可原子替换的临时数据库策略中执行恢复。
5. 按外键依赖顺序写入数据。
6. 执行外键、唯一约束、行数和关键关系校验。
7. 全部成功后才切换为恢复后的数据库。
8. 任一步骤失败，回滚并保留原数据。
9. 恢复后重新初始化 Repository 和状态层，恢复任务系统。

不得直接先清空现有数据库再尝试导入。若 SQLite 事务无法覆盖所需 DDL/替换步骤，应使用临时数据库完整恢复、校验后原子切换的设计，并说明文件锁处理。

### 4.7 数据保留矩阵

实施前形成明确配置，初始建议如下（最终期限可由产品配置决定）：

| 数据类型 | 默认分类 | 删除策略 |
|---|---|---|
| 用户订阅、来源配置、分类偏好、收藏/手工标记 | 用户资产 | 不做自动清理 |
| 原始文章与来源关联 | 可再生但有价值 | 依据保留策略，保护日报/事件引用 |
| Agent SearchCandidate | 可再生数据 | 可配置短期保留 |
| Worker 运行明细 | 审计数据 | 可配置保留期限，摘要统计可更久 |
| 成功/失败任务记录 | 运行审计 | 分层保留，保留必要错误摘要 |
| 预算与费用台账 | 财务/审计数据 | 不与普通任务日志一起清理 |
| 事件聚合与合并/拆分审计 | 结构化用户内容 | 删除前检查文章和日报引用 |
| 日报与用户编辑内容 | 用户资产 | 默认不自动删除 |

### 4.8 验收标准

- [ ] 运行时迁移 v1–v14 与 SQL 镜像逐版本一致，自动校验加入测试。
- [ ] 不修改任何历史迁移；空库可升级到最新版本。
- [ ] 真实 SQLite 数据库完成导出→校验→完整恢复→关系校验闭环。
- [ ] Merge Import 不删除备份中不存在的旧记录，并明确展示合并语义。
- [ ] Full Restore 会移除备份中不存在的旧记录，但仅在完整校验成功后切换。
- [ ] 恢复失败时原数据库数据完整保留。
- [ ] 导出过程中并发写入不会产生跨表不一致快照。
- [ ] 备份损坏、checksum 错误、未知 schemaVersion 均明确拒绝。
- [ ] 清理操作不会删除仍被日报、事件、收藏或其他用户资产引用的数据。
- [ ] 数据清理有 dry-run 统计和确认步骤。

---

## 5. P9.3：安全边界与外部输入治理

### 5.1 目标

从“有安全类”升级为“真实生产调用路径经过安全边界且可测试”。重点覆盖 SSRF、DNS 变化、重定向、恶意 HTML、Prompt Injection 和凭据泄漏。

### 5.2 模块边界

- `UrlSecurityPolicy`：URL 规范化、scheme/host/port 限制。
- DNS/IP Guard：检查全部 A/AAAA 结果，禁止私网、回环、链路本地、保留地址、云元数据地址。
- SecureHttpClient：统一连接策略、重定向逐跳检查、响应大小/超时限制。
- SafeContentFetcher：唯一正文下载入口。
- CandidateValidator：只负责候选结构和来源质量校验，不代替实际网络安全校验。
- Prompt Builder：网页内容作为不可信数据传入模型，不能混入 system/developer 指令。
- Logging：统一敏感字段脱敏。

### 5.3 预计修改文件

| 文件 | 修改要求 |
|---|---|
| `lib/services/security/url_security_policy.dart` | 补充边界条件和 DNS 变化策略；明确残余风险 |
| `lib/services/collectors/collector_interface.dart` | 确保真实 Fetcher 全程使用安全客户端 |
| `lib/services/agents/result_ingestion_service.dart` | 候选到正文采集路径 fail-closed |
| `lib/services/agents/agent_factory.dart` | 统一安全客户端注入，不允许自行 new 裸客户端 |
| `lib/services/security/**` | 按现有职责补测试和必要接口 |
| `lib/services/editorial/**`、`lib/services/agents/**` | 明确不可信网页文本与 Prompt 指令隔离 |
| `lib/core/**logging**` 或实际日志模块 | API Key、Cookie、Authorization、URL 查询参数脱敏 |
| `test/security/**` | DNS、HTTP、重定向、HTML、Prompt Injection 和日志测试 |

### 5.4 必须覆盖的测试

1. 混合公网/私网 A 记录：只要解析结果中存在禁止地址，按策略拒绝。
2. IPv6 回环、链路本地、ULA、IPv4-mapped IPv6、保留地址和云元数据地址。
3. DNS 首次为公网、随后变化为私网的测试；说明 DNS pinning 或连接层限制如何降低 TOCTOU 风险。
4. 重定向逐跳校验：公网 URL 跳转私网、跨协议跳转、HTTPS 降级、循环跳转。
5. 端口限制、用户名密码 URL、编码绕过、IP 字面量和异常主机名。
6. 超大响应、压缩炸弹风险、慢速响应、错误 Content-Type 和无效字符集。
7. 恶意 HTML、脚本、隐藏文本、伪造正文和超长页面。
8. Prompt Injection 诱导模型泄露密钥、调用未授权工具或改变系统指令。
9. API Key、Bearer Token、Cookie、敏感 URL 查询参数不得进入日志。
10. 必须从真实 `SafeContentFetcher` / `ResultIngestionService` 调用路径断言请求被拦截；不能只测纯 Validator。

### 5.5 验收标准

- [ ] 采集和 Agent 结果接入没有裸 HTTP 旁路。
- [ ] DNS A/AAAA 全量检查，失败时 fail-closed。
- [ ] 每次重定向均重新执行安全校验。
- [ ] HTTPS 降级按策略拒绝。
- [ ] 真实 Mock HTTP Server 测试证明禁止目标未收到请求。
- [ ] Prompt Injection 测试证明网页内容不能覆盖系统指令或获得额外工具权限。
- [ ] 日志扫描测试未发现测试密钥、Cookie 或 Authorization 原文。
- [ ] 文档说明 DNS Rebinding / 连接层 IP pinning 的残余风险，不得宣称“绝对防护”。

---

## 6. P9.4：响应式 UI 基础设施

### 6.1 目标

建立统一的布局约束和断点策略，解决固定宽度、窄屏拥挤、字体放大溢出、横竖屏不适配和导航空间不足。

### 6.2 当前问题

- `home_app_bar.dart` 搜索框固定宽度约 190px，右侧操作按钮在窄屏容易拥挤。
- `responsive.dart` 断点数量少，首页在平板/小窗口切换双栏后内容列可能过窄。
- `hero_banner.dart` 高度固定，动态字体可能挤压内容。
- Tab 使用 switch 创建不同子树，切换时可能销毁页面状态。
- 部分网格、订阅卡片和详情布局使用固定列数/固定宽度。

### 6.3 模块边界

**Responsive Tokens**
- 定义 compact / medium / expanded 等窗口类别。
- 提供内容最大宽度、页面边距、网格列数、导航模式等布局参数。
- 断点依据可用宽度而非设备型号。

**Scaffold / Navigation**
- 统一处理窄屏底部导航、宽屏侧边导航或导航栏。
- 页面容器统一安全区和滚动行为。

**Screen**
- 只消费 Responsive Tokens，不自行定义互相冲突的断点。
- 避免将固定尺寸作为布局前提；装饰尺寸可固定，内容容器应弹性。

### 6.4 预计修改文件

| 文件 | 修改要求 |
|---|---|
| `lib/core/responsive.dart` | 增加窗口类别、内容约束、网格/导航布局参数 |
| `lib/widgets/home/home_app_bar.dart` | 搜索框弹性布局；窄屏折叠次要操作 |
| `lib/widgets/home/hero_banner.dart` | 高度自适应内容与文字缩放 |
| `lib/screens/home_screen.dart` | 页面状态保持策略；避免无条件初始化所有 Tab |
| `lib/widgets/**navigation**` 或实际导航组件 | 统一窄/宽屏导航布局 |
| `lib/screens/**` | 逐页替换固定宽度/硬编码断点 |
| `test/widgets/**` | 多尺寸、方向、字体缩放布局测试 |

### 6.5 适配矩阵

至少测试以下逻辑尺寸（不是仅按设备型号测试）：

| 场景 | 尺寸/参数 | 重点 |
|---|---|---|
| 极窄手机 | 320×640 | AppBar、按钮、卡片 |
| 常见手机 | 360×800、390×844 | 首页信息密度 |
| 大屏手机 | 430×932 | 留白与卡片宽度 |
| 小窗口/折叠态 | 600×900 | 单栏/双栏切换 |
| 平板临界 | 720×900、900×1200 | 列宽与导航 |
| 桌面窗口 | 1024×768、1280×800 | 最大内容宽度 |
| 横屏 | 844×390、1024×600 | 高度受限场景 |
| 字体缩放 | 1.0、1.3、1.5、2.0 | 溢出、截断、按钮高度 |

另需覆盖 SafeArea、键盘弹出、系统状态栏、长标题、超长 URL、多语言长度和动态文本。

### 6.6 页面状态保持策略

- 不建议简单把所有 Tab 无条件放入 IndexedStack，避免所有页面提前初始化和发起请求。
- 使用懒加载 + 已初始化页面保持状态的策略。
- 页面首次访问才初始化数据。
- Tab 切换保留滚动位置、筛选条件和分页位置。
- 显式刷新才触发刷新；重新进入页面不应无条件重复请求。

### 6.7 验收标准

- [ ] 上述尺寸与字体缩放矩阵无 RenderFlex overflow / RenderBox layout exception。
- [ ] 搜索框与 AppBar 操作在 320px 宽度下仍可访问。
- [ ] Hero 内容在 2.0 字体缩放下完整可读或采用明确的滚动/折叠策略。
- [ ] 页面容器有合理最大宽度，不在桌面/平板无限拉伸。
- [ ] Tab 首次访问才加载，切换后滚动与筛选状态保留。
- [ ] 横屏、键盘、安全区场景下无关键操作被遮挡。
- [ ] 不以大量省略号或缩小字体作为唯一适配手段。
- [ ] 关键控件语义标签、焦点顺序和触控区域满足可访问性要求。

---

## 7. P9.5：页面级体验与交互整改

### 7.1 目标

在 P9.4 布局基础设施稳定后逐页修复交互和信息架构。每个页面必须覆盖 loading / empty / error / partial / success 状态，且状态与真实业务数据一致。

### 7.2 页面整改清单

| 页面/模块 | 预计文件 | 主要整改 |
|---|---|---|
| 首页 | `lib/screens/home_screen.dart`、`lib/widgets/home/**` | 信息层级、订阅入口、最新新闻列表、刷新状态、Tab 状态保持 |
| 新闻列表/详情 | `lib/screens/**news**`、对应 widgets | 长标题、正文排版、来源/时间/事件关联、加载失败和正文缺失状态 |
| 发现页 | `lib/screens/**discover**` | 分类网格按宽度自适应；空数据和加载失败状态 |
| 分类页 | `lib/screens/categories/**` | 分类树避免递归构建过重；分页使用真实 cursor/page 状态，不固定 offset=20 |
| 事件页 | `lib/screens/events/event_screen.dart` | 宽屏详情布局、文章来源追溯、事件合并/拆分状态展示 |
| Agent 任务中心 | `lib/screens/agents/agent_task_screen.dart` | 历史批次与 Worker 明细由 State 管理；分页、取消、重试、部分成功状态 |
| 订阅页 | `lib/screens/**subscription**` | 卡片不固定 68px；订阅编辑、来源共享和分类条件清晰 |
| 信息源管理 | 对应 source screens/widgets | 来源启停、采集状态、错误和上次成功时间明确 |
| 诊断页 | `lib/screens/diagnostics/**` | 任务/队列/预算/网络状态可追溯，避免只显示无上下文数字 |
| 设置/维护 | `lib/screens/settings/**` | 备份恢复语义区分、危险操作二次确认、清理预览 |

> 上表中带通配符的路径是模块定位范围，不是要求按字面创建文件。实施 Agent 必须先列出仓库真实路径，再确定改动清单。

### 7.3 Agent 历史 Worker 明细专项

当前审查发现 `AgentTaskScreen` 的历史明细加载依赖可选 Repository；正常入口未传入时可能直接 return。

整改要求：
- Repository 注入由 State / ViewModel 持有，不由页面临时可选参数控制。
- State 提供分页查询接口、加载状态、错误状态和批次切换逻辑。
- 切换批次时取消过期查询或使用 requestId 防止旧结果覆盖新选择。
- Worker 明细展示 provider、状态、耗时、结果数量、失败原因；敏感查询内容按需脱敏。
- 空批次、部分成功、全部失败和历史数据缺字段均有 UI。

### 7.4 分类分页专项

- 删除固定 offset=20 的假分页语义。
- Repository 提供 limit/cursor 或明确 page/offset 协议。
- 分页排序必须稳定，防止新增文章后翻页重复或遗漏。
- 分类树使用惰性构建/可展开节点，避免一次性构建所有文章子树。
- 用户手工分类锁定必须优先于自动分类刷新。

### 7.5 可访问性与交互

- 重要按钮提供语义标签。
- 图标按钮具备可读 tooltip/semantics。
- 键盘焦点顺序合理，弹窗关闭后焦点返回触发控件。
- 触控目标大小合理。
- 错误信息提供可执行的恢复动作，不只显示“失败”。
- 危险操作（清库、完整恢复、删除来源）明确说明影响范围。

### 7.6 验收标准

- [ ] 所有页面有 loading / empty / error / partial / success 状态设计。
- [ ] Agent 历史批次 Worker 明细可从正常应用入口加载。
- [ ] 快速切换批次不会出现旧结果覆盖当前结果。
- [ ] 分类分页不依赖固定 offset 常量，连续翻页无重复/遗漏。
- [ ] 订阅、来源、分类、事件的关键操作均可从 UI 完成并持久化。
- [ ] 删除/恢复/清理等危险操作有预览、确认和结果报告。
- [ ] 页面刷新、返回、切 Tab 后状态行为一致且可测试。
- [ ] 主要交互具备语义标签、键盘焦点和可读错误提示。

---

## 8. P9.6：性能、可观测性、自动化测试与发布门禁

### 8.1 目标

把“本地测试通过”转化为可重复的工程验收。建立可追踪的任务链、性能基准和 CI 门禁，避免只凭人工浏览判断质量。

### 8.2 可观测性边界

所有任务日志应关联：
- taskId
- batchId
- runId
- attemptId
- providerId
- taskType
- 状态迁移时间
- 阶段耗时
- 错误分类

不得记录 API Key、Authorization、Cookie、完整凭据或不必要的整篇正文。日志需要长度限制和敏感 URL 参数脱敏。

### 8.3 测试分层

| 层级 | 覆盖范围 |
|---|---|
| Unit | 状态机、取消 Token、重试策略、响应式断点、分类/排序 |
| Repository | SQLite 事务、外键、分页、迁移、幂等 |
| Service | Queue、Orchestrator、Backup、SafeFetcher |
| Contract | SearchProvider、LLM 结构化输出、TaskType handler |
| Integration | 真实 SQLite + Mock HTTP + Mock LLM |
| Security | SSRF、DNS、重定向、Prompt Injection、日志脱敏 |
| Widget | 多尺寸、字体缩放、页面状态和交互 |
| E2E | UI 发起搜索 → 队列 → Worker → 正文采集 → 去重/分类 → 结果展示 |

真实第三方 API 测试必须可选，CI 不得因为缺少个人 API Key 而失败。

### 8.4 性能基准

固定数据集至少测量：
- 100 / 1,000 / 10,000 篇文章分页和滚动。
- 100 个分类的树构建、筛选和切换。
- 5 个 Worker 并发时的队列等待、吞吐和失败率。
- 多批次任务运行时 SQLite 写入冲突、事务耗时。
- Markdown 正文渲染长文耗时。
- 首页首屏加载、Tab 首次加载、返回页面恢复耗时。
- 长时间运行内存增长和 Stream/Timer 泄漏。

基准结果必须记录设备/模拟环境、数据规模、构建模式和测量方法。没有测量数据，不得声称性能已优化。

### 8.5 CI / 本地验收命令

按项目实际脚本调整，但至少覆盖：

```bash
dart format --output=none --set-exit-if-changed .
flutter analyze
flutter test
```

另需：
- 迁移镜像一致性测试。
- 关键集成测试。
- Widget 适配测试。
- 安全边界测试。
- release 构建验证（目标平台按项目当前支持范围）。
- 依赖审计和敏感信息扫描（工具可用时）。
- GitHub Actions 必须有可观察的运行结果；没有 workflow 记录不能写成“CI 通过”。

### 8.6 发布门禁

任何阶段合并前必须：
1. 代码格式化。
2. 静态分析无新增问题。
3. 相关单元/Repository/Widget/集成测试通过。
4. 数据库变更有迁移和升级测试。
5. 安全变更有负向测试。
6. UI 变更有多尺寸截图或测试证据。
7. 无未解释的 TODO、空实现、吞异常或绕过路径。
8. 更新修复日志和文档。
9. 报告实际执行的命令、结果和未完成项。

### 8.7 验收标准

- [ ] 全量 `flutter analyze` 通过。
- [ ] 全量 `flutter test` 通过，失败项为 0；如存在已知跳过项需列明原因。
- [ ] 关键 E2E 覆盖生产任务入口。
- [ ] 迁移、备份恢复、安全、UI 适配测试纳入 CI。
- [ ] 性能基准有可重复记录和前后对比。
- [ ] 任务日志可从 UI 或诊断输出追溯到具体阶段。
- [ ] 日志脱敏测试通过。
- [ ] Release 构建成功，构建产物与版本信息明确。
- [ ] CI 状态来自真实 workflow run，不以本地测试代替。

---

## 9. 阶段依赖、执行顺序与交付物

### 9.1 依赖关系

```text
P9.0 生产依赖组装与统一入口
  |
  v
P9.1 生命周期、取消、超时、重试、恢复
  |
  +----------+
  |          |
  v          v
P9.2 数据可靠性  P9.3 安全边界验收
  |          |
  +-----+----+
        |
        v
P9.4 响应式 UI 基础设施
        |
        v
P9.5 页面体验与交互
        |
        v
P9.6 性能、集成测试与发布门禁
```

P9.2 和 P9.3 在 P9.1 通过后可并行安排，但必须分别验收；P9.4 不得提前大规模改页面。

### 9.2 交付物矩阵

| 阶段 | 必须交付 |
|---|---|
| P9.0 | Composition Root、统一 Task API、生产任务路由测试、调用图 |
| P9.1 | 生命周期状态机、HTTP 取消、幂等重试、恢复与关闭测试 |
| P9.2 | 迁移镜像校验、备份格式规范、Merge/Restore 闭环、保留策略 |
| P9.3 | 真实网络安全测试集、Prompt Injection 隔离测试、日志脱敏 |
| P9.4 | 响应式 Token、断点矩阵、导航/Tab 状态测试 |
| P9.5 | 页面逐项整改、交互测试、无障碍检查 |
| P9.6 | CI 门禁、E2E、性能基准、发布验收报告 |

### 9.3 每个阶段的提交报告格式

```text
阶段：
基线 commit：
本次目标：
修改文件（逐项列出）：
复用的现有实现：
新增模块：
删除/替换的旧路径：
数据库迁移：
安全影响：
测试命令：
测试结果（通过/失败/跳过数量）：
CI workflow 链接：
UI 尺寸/字体矩阵：
未完成项：
风险与下一阶段阻塞：
```

### 9.4 严格停止条件

出现以下任一情况，Agent 必须停止修改并报告，不得猜测：
- 当前主分支已与本计划基线显著不同。
- 发现已有同职责实现，且无法判断应保留哪一个。
- 需要修改历史数据库迁移。
- 任务状态/表结构变更可能导致旧数据不可读。
- 安全策略需要降级才能通过测试。
- 备份恢复无法保证失败回滚。
- UI 修复需要删除现有功能或改变未确认的产品行为。

---

## 10. 全局完成定义（Definition of Done）

P9 全部完成必须同时满足：

- [ ] 所有生产顶层任务统一进入一个应用级任务系统。
- [ ] 不存在 queue 缺失后直接执行的静默旁路。
- [ ] 任务取消、超时、重试和恢复具备真实副作用测试。
- [ ] Agent Orchestrator 生命周期唯一且可验证。
- [ ] 备份合并导入和完整恢复语义明确、实现正确。
- [ ] 迁移 SQL 镜像与运行时迁移一致。
- [ ] 用户资产和可再生数据具有明确保留策略。
- [ ] 真实采集链通过 SSRF、DNS、重定向和恶意内容测试。
- [ ] Prompt Injection 不会提升网页内容权限。
- [ ] 主要页面通过多尺寸、字体缩放、横竖屏和键盘场景。
- [ ] 页面状态、分页、历史任务明细和危险操作交互正确。
- [ ] 性能基准可重复，CI 和 Release 构建有真实证据。
- [ ] README、架构文档、修复日志与实际实现一致。

**P9 的核心验收不是“新增了多少功能”，而是生产执行链可控、用户数据可恢复、外部输入受约束、UI 可用且质量可重复验证。**

---

## 11. 给代码 Agent 的执行指令

执行本计划时，必须遵守以下流程：

1. 开始前拉取最新主分支，记录 HEAD SHA；不得直接假设基线仍为 `ea423cf`。
2. 先阅读本文件、`MD/fixmove/architecture_roadmap_P3.1-P8.md`、README、修复日志和目标模块代码。
3. 每次只执行一个阶段；当前默认从 P9.0 开始。
4. 修改前先提交：现状调用图、文件清单、复用点、数据库影响、测试计划。
5. 先补测试，再做最小范围实现；不要以重写代替定位问题。
6. 每次改动后运行相关测试，再运行静态分析。
7. 不得伪造测试结果、CI 状态或 UI 验收证据。
8. 不得将“代码已写”描述成“生产流程已验证”。
9. 不得把 Mock Provider 的结果描述成真实搜索。
10. 不得修改历史迁移、绕过安全校验或删除旧功能来通过测试。
11. 每阶段完成后更新修复日志，列出实际修改文件、命令、通过/失败/跳过数量和剩余风险。
12. 阶段验收未通过，不得开始下一阶段。

**本计划建议的第一条执行任务：P9.0-A，先绘制生产任务调用图并证明 Collection、Subscription Scheduler、Agent Search 三条入口当前分别经过哪些对象；未完成调用图和测试设计前，不修改代码。**
