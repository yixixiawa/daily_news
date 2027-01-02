# daily_news 整改过程记录

依据：`MD/fixplan.txt`（模块级整改方案，按阶段执行，完成验收后进入下一阶段）。

本文件记录每个阶段实际发生的事件、改动范围、验证结果与遗留边界；只记录真实执行的动作，
不把未实现的阶段标为完成。

## 事件总览（已记录）

| 编号 | 日期 | 阶段 | 事件 | 状态 |
| --- | --- | --- | --- | --- |
| E-01 | 2026-12-23 | P0 | 数据库升级至 v6，保留 v1-v5 迁移不变，新增信息源/入口/订阅四表 | 已完成 |
| E-02 | 2026-12-23 | P0 | 新增独立 `SourceRepository`、`SubscriptionRepository`，未堆入 `DatabaseService` | 已完成 |
| E-03 | 2026-12-23 | P0 | 新增 `SourceState`、`SubscriptionState`，与 `AppState` 分离 | 已完成 |
| E-04 | 2026-12-23 | P0 | 设置页新增「信息源与订阅」入口及来源/订阅管理界面 | 已完成 |
| E-05 | 2026-12-23 | P0 | 信息源与入口 CRUD、启停、类型初判、真实 HTTP 连通性检测、删除影响确认 | 已完成 |
| E-06 | 2026-12-23 | P0 | 订阅多来源组合、来源共享、独立启停；删订阅不删来源 | 已完成 |
| E-07 | 2026-12-23 | P0 | 信息源配置与域名安全白名单完全独立；检测限 64 KiB / 12 秒 / 不跟随重定向 / 不采集正文 | 已完成 |
| E-08 | 2026-12-23 | P0 | 同步更新 `README.md`、`db/migrations.sql`，12 项 P0 测试，全量 50 项通过 | 已完成 |
| E-09 | 2026-12-23 | P1 | 新增 `xml`/`html` 解析依赖，数据库升级至 v7（`raw_articles`、`article_sources`） | 已完成 |
| E-10 | 2026-12-23 | P1 | 新增 `ArticleRepository`：内容指纹去重、多来源关联、单事务写入与独立查询 | 已完成 |
| E-11 | 2026-12-23 | P1 | 新增统一采集接口与 `SafeContentFetcher`：安全 URL 校验、不跟随重定向、15 秒超时、2/4 MiB 体积上限 | 已完成 |
| E-12 | 2026-12-23 | P1 | 新增 `RssCollector`（RSS 2.0 / Atom）、`WebpageCollector`、`SitemapCollector`，发现与提取分离 | 已完成 |
| E-13 | 2026-12-23 | P1 | 新增 `HtmlCleaner` / `ArticleExtractor` / `ContentNormalizer`：噪声清洗、正文提取、日期/空白标准化、失败状态与原因 | 已完成 |
| E-14 | 2026-12-23 | P1 | 新增 `CollectionService` 与 `CollectionState`：统一任务状态、服务层数量上限、入口健康回写 | 已完成 |
| E-15 | 2026-12-23 | P1 | 删除 `ai_service.dart` 中逐关键词 280ms 模拟检索进度；不凭空生成内容 | 已完成 |
| E-16 | 2026-12-23 | P1 | 界面接入「立即采集」与「原始文章」独立查询页 | 已完成 |
| E-17 | 2026-12-23 | P1 | 新增 17 项 P1 测试（迁移、采集 Mock、提取、去重/回滚、调度、无假进度）；`flutter analyze` 零问题，`flutter test` 67 项通过 | 已完成 |
| E-18 | 2026-12-23 | P1 | 同步更新 `README.md` 与 `db/migrations.sql`；格式化新增代码 | 已完成 |
| E-19 | 2026-12-24 | P2 | 数据库升级至 v8：新增 `collection_policies`、`resource_budgets`、`budget_daily_usage`，v1-v7 未改动，`db/migrations.sql` 已同步 | 已完成 |
| E-20 | 2026-12-24 | P2 | 新增 `CollectionPolicy` / `ResourceBudget` / `BudgetSnapshot` / `BudgetUsage` 模型与 `PolicyRepository` / `BudgetRepository`（每日消耗原子累加） | 已完成 |
| E-21 | 2026-12-24 | P2 | 新增 `ContentFilter`、`CollectionPolicyEngine`（入口 > 来源 > 订阅优先级与多维度筛选）及自然语言规则本地草稿解析器 | 已完成 |
| E-22 | 2026-12-24 | P2 | 新增 `ResourceBudgetManager`：任务快照、串行锁 + SQLite 事务、单任务/每日/单来源/单入口文章上限、请求/字节上限、AI Token/调用/费用校验、stop/truncate/warn 策略 | 已完成 |
| E-23 | 2026-12-24 | P2 | `CollectionService` / `CollectionState` 接入规则筛选与预算执行；`BudgetStopException` 在三个 Collector 中向上传递，不降级为单篇失败；采集后不超额写入 | 已完成 |
| E-24 | 2026-12-24 | P2 | 新增采集规则页、资源预算页与订阅菜单入口；规则草稿可检查修改后保存；预算页展示今日执行（计划/实际/剩余），采集结果展示计划量、实际量、剩余量与停止原因 | 已完成 |
| E-25 | 2026-12-24 | P2 | 新增 14 项 P2 测试（v8 迁移 2、规则与解析 5、预算 4、集成 2、UI 1）；`flutter analyze` 零问题，`flutter test` 全量 81 项通过；更新 `README.md` 与 `db/migrations.sql` 并格式化 P2 代码 | 已完成 |
| E-26 | 2026-12-24 | P3 | 数据库升级至 v9：`subscription_profiles` 追加 `collection_policy_ids` / `resource_budget_id` / `editorial_template_id` 并回填旧数据，新增 `subscription_schedules` 与 `scheduled_task_runs`；v1-v8 未改动，`db/migrations.sql` 同步 | 已完成 |
| E-27 | 2026-12-24 | P3 | 新增 `SubscriptionSchedule`、`ScheduledTaskRun`、`ScheduleRepository`；扩展 `SubscriptionProfile`，规则/预算 Repository 同步方案引用并递增配置版本 | 已完成 |
| E-28 | 2026-12-24 | P3 | 新增 `SubscriptionScheduler` 与 `ScheduledCollectionRunner`：手动/每日/每周、仅 WiFi、单来源独立调度、暂停恢复、失败重试、时间槽唯一防重、订阅级串行锁、手动覆盖并取消待重试任务 | 已完成 |
| E-29 | 2026-12-24 | P3 | 新增 `SchedulerHost`（进入主界面后 30 秒检查、恢复前台补检、无网络跳过）；订阅页新增「立即执行」「定时调度」，调度页支持配置/暂停/查看执行记录 | 已完成 |
| E-30 | 2026-12-24 | P3 | 新增 13 项 P3 测试（v9 迁移 2、调度与共享来源 8、界面 1、自动触发宿主 2）；`flutter analyze` 零问题，`flutter test` 全量 94 项通过；更新 `README.md`、`db/migrations.sql` 与整改日志 | 已完成 |

## 阶段明细

### P0：信息源基础设施与订阅模型（已完成）

- 迁移 v6：`source_registry`、`source_endpoints`、`subscription_profiles`、`subscription_sources`，
  外键级联与索引；v1-v5 未改动。
- 入口识别与连通性检测：`SourceDetector`、`EndpointInspector`；识别失败不伪装成功。
- 删除来源前展示入口数与受影响订阅，确认后在事务中删除来源、入口与关联。
- P0 验收：`flutter analyze` 零问题，`flutter test` 50 项通过（原有 38 + 新增 12）。
- 边界：P0 不采集文章；原有首页布局修改与 `MD/` 文件未改动；未执行 Git 提交。

### P1：真实内容采集与原始文章存储（已完成）

- 迁移 v7：`raw_articles`（`content_hash` 唯一、发布时间与采集时间分列、提取状态与错误）
  与 `article_sources`（`article_id + source_id + endpoint_id` 复合主键，外键级联到来源/入口）。
  删除信息源不会删除共享原始文章。
- 采集链路：`SourceEndpoint` → `CollectionService` → `Collector`（RSS/Atom、网页、Sitemap）
  → `HtmlCleaner` / `ArticleExtractor` / `ContentNormalizer` → `ArticleRepository`。
- 隔离与上限：单入口默认 20 篇，响应体 2 MiB（硬上限 4 MiB），15 秒超时，不跟随重定向；
  信息源注册表与域名安全白名单保持独立。
- 去重与来源关系：按内容指纹去重；同一文章从多来源发现只存一份正文并保留全部来源关联；
  失败后按同 URL 补全正文而不是产生重复行。
- 明确失败：正文提取失败记录 `extraction_status` 与 `extraction_error`，不调用 AI 补写原文；
  网络失败时文章不落库，仅更新入口健康状态。
- 验证：`flutter analyze` 零问题，`flutter test` 67 项全部通过，新增 17 项覆盖迁移回放、
  RSS/Atom/网页/Sitemap Mock 采集、HTML 清洗、指纹与日期标准化、事务回滚、持久化、
  上限执行、健康回写与移除模拟检索进度。
- 边界：P2 自定义采集规则与资源预算、P3 调度、P4 AI 编译重构尚未实现；
  当前 AI 日报仍按原关键词流程运行，不会把模型知识冒充本次采集结果。

### P2：自定义采集规则与资源预算（已完成）

- 迁移 v8：`collection_policies`（按订阅/来源/入口的规则配置）、`resource_budgets`（按订阅唯一，
  A 单来源 / B 全局采集 / C AI 编译 / D 最终日报四组限制）、`budget_daily_usage`
  （主键 `budget_id + usage_date + source_id + endpoint_id`，记录文章、请求、输入/输出 Token、AI 调用与费用）。
  v1-v7 迁移脚本保持不变；`db/migrations.sql` 与运行时迁移一致。
- 规则引擎：`CollectionPolicy` 支持包含/排除关键词（AND/OR 与 NOT 排除）、包含/排除正则、
  内容类型、语言、时间窗口/自定义范围、最低相关度与优先级；`CollectionPolicyEngine.resolve`
  按入口 > 来源 > 订阅再按 `priority`、`updatedAt` 选择唯一生效规则。
  自然语言规则为本地确定性解析，仅生成可编辑草稿，必须手动保存，不能绕过预算与安全限制。
- 预算执行：`ResourceBudgetManager` 在任务开始时生成 `BudgetSnapshot`，之后修改预算只影响新任务；
  同一预算在 isolate 内串行加锁，并在 SQLite 事务中累加每日台账，任务失败不丢已消耗记录；
  单任务、每日、单来源、单入口文章上限与请求/字节/AI Token/调用/费用上限分别校验；
  `stop` 立即停止，`truncate` 按相关度与发布时间优先保留，`warn` 只提示、不能绕过硬上限。
- 采集接入：`CollectionService` 先规则筛选再申请文章额度，预算不足时不写入、不继续发起超额请求；
  `BudgetStopException` 在 RSS / 网页 / Sitemap Collector 中向上抛出，避免被吞成单篇失败。
- 界面：订阅菜单新增「采集规则」「资源预算」入口；预算页显示今日计划量、实际量与剩余量；
  信息源详情展示最近一次任务的计划量、实际量、剩余量与停止原因。
- 验证：`flutter analyze` 零问题，`flutter test` 全量 81 项全部通过（原有 67 + 新增 14：
  v8 迁移 2、规则与解析 5、预算执行 4、采集集成 2、界面 1）。
- 边界：P3 自动调度、P4 AI 编译与最终日报生成尚未实现；`reserveAi` 与每日费用预算校验已在预算层
  和单测中完成，但尚未接入真实 AI 调用链（P4 接入时不得绕过本层）。`maxConcurrency` 已配置并受快照
  约束，当前手动采集按入口顺序执行；`mergeDuplicateEvents` 已持久化，去重编译待 P4 使用。
  本阶段自然语言规则使用本地确定性解析，不调用外部模型。

### P3：订阅方案与多信息源调度（已完成）

- 迁移 v9：`subscription_profiles` 追加 `collection_policy_ids`、`resource_budget_id`、
  `editorial_template_id`，并从已有 `collection_policies` / `resource_budgets` 回填引用；
  新增 `subscription_schedules`（订阅或单来源范围唯一，频率/时间/星期/网络条件）与
  `scheduled_task_runs`（触发方式、时间槽、状态、尝试次数、重试时间、结果统计）。v1-v8 未改动。
- 方案配置与引用：`SubscriptionProfile.copyWith` 递增 `config_version`；`PolicyRepository` 创建/移动/删除规则
  与 `BudgetRepository` 保存/删除预算时同步方案引用字段。`editorial_template_id` 仅持久化，
  编译模板表与 AI 使用属于 P4。
- 调度语义：`SubscriptionScheduler` 支持手动、每日、每周；`NetworkRequirement.wifi` 仅在 WiFi/以太网执行；
  `sourceId == null` 调度整个订阅，非空只调度该来源。暂停订阅或单个调度后，到期检查与待重试任务均跳过；
  恢复后按当前时间槽判断，不补跑已错过的历史槽位。
- 防重与竞争：定时任务以 `(schedule_id, scheduled_slot)` 唯一索引原子占位，同槽重复轮询/并发调度只执行一次；
  同一订阅的定时、重试、手动任务使用进程内串行锁，不同订阅可并行；手动任务记录使用空时间槽，可重复手动执行。
  手动执行在单个事务内写入手动记录、取消同范围待重试任务并写入当前槽覆盖占位；只手动执行单个来源时，
  只覆盖该来源的独立调度，不阻止整个订阅的自动调度。
- 重试：定时任务返回 `failed` 时延迟 5 分钟重试，默认最多 2 次（首次 + 1 次重试）；
  成功后结束，超过次数标记失败；手动执行不自动重试。
- 共享来源与隔离：`ScheduledCollectionRunner` 复用 P1/P2 的真实采集、规则筛选与预算链路；
  多订阅共享同一来源时原始文章按内容指纹只存一份并保留来源关联，各订阅按自己的规则与预算执行；
  删除订阅级联其调度/执行记录与规则/预算，不删除 `source_registry` 中供其他订阅使用的来源。
- 自动触发与界面：`SchedulerHost` 在主界面挂载后每 30 秒调用一次 `runDue`，应用恢复前台时立即补检；
  无网络时直接跳过且不占时间槽。订阅管理菜单支持「立即执行」「定时调度」；调度页支持整个订阅与各来源配置、
  暂停/恢复、手动配置说明与最近执行记录（结果、新增文章、重试次数、错误）。
- 验证：`flutter analyze` 零问题，`flutter test` 全量 94 项通过（原有 81 + 新增 13：
  v9 迁移 2、方案引用与调度/共享来源 8、界面 1、自动触发宿主 2）。测试覆盖多订阅独立预算与规则、
  共享来源不重复存文章、暂停隔离、删除订阅保留来源、时间槽防重、仅 WiFi 跳过可补执行、失败重试、
  手动覆盖不竞争、单来源手动不覆盖整个订阅、手动取消待重试任务、界面配置与自动触发。
- 边界：当前自动调度为应用内定时器与前台恢复补检，应用被系统完全终止时不会由系统后台唤醒；
  定时任务按入口顺序执行，`maxConcurrency` 仍为 P2 预算快照配置项，未实现并发采集；
  未接入真实 AI 编译，`editorial_template_id` 与 P4 的编译模板/日报生成尚未实现。

## 后续阶段事件记录位置

P4 及之后的事件将按相同编号规则（E-31 起）继续追加到「事件总览」与「阶段明细」。

---

## P9.0-A：生产任务调用图与测试设计（修改前核对）

- 基线 commit：`229d83f`（`MD/fixmove/quality_roadmap_P9.0-P9.6.md` 引入）
- 依据：`MD/fixmove/quality_roadmap_P9.0-P9.6.md` §0.1、§2、§11

### 现状调用图（生产路径，实线=实际执行，虚线=存在但未接入生产）

```mermaid
graph TD
  MAIN["main.dart / DailyNewsApp"] --> CS["CollectionState(orchestrator: null)"]
  MAIN --> ATS["AgentTaskState(_injectedOrchestrator: null)"]
  MAIN --> SH["SchedulerHost(schedulerFactory: null)"]
  MAIN --> HOST["SchedulerHost.runDue() 定时宿主"]

  CS -->|"collectEndpoint: useQueue=false"| TRACK["CollectionState._trackTask"]
  CS -->|"collectSource: useQueue=true 但 queue=null"| TRACK
  TRACK -->|"queue==null 分支"| DIRECT1["直接执行 CollectionService.collectEndpoint"]
  TRACK -.->|"仅 orchestrator!=null"| ORCH["TaskOrchestrator"]

  ATS -->|"startSearch"| GET["_orchestrator getter 每次新建实例"]
  GET --> AO["AgentOrchestrator.run()"]
  ATS -->|"cancelCurrent"| GET2["_orchestrator getter 再次新建实例"]
  GET2 --> AO2["不同实例 → cancel 找不到 token"]

  HOST -->|"createSubscriptionScheduler(db)"| SCHED["SubscriptionScheduler(orchestrator: null)"]
  SH -.->|"未注入"| SCHED
  SCHED -->|"orchestrator==null"| DIRECT2["直接执行 runner(context)"]

  BRIDGE["QueueSchedulingBridge（仅测试引用）"] -->|"注册 subscriptionCollection / sourceCollection"| ORCH
  BRIDGE --> SCHED2["SubscriptionScheduler(orchestrator: 已注入)"]
  SCHED2 -->|"submitAndWait"| ORCH
  ORCH --> QUEUE["TaskQueue / TaskExecutor / TaskRepository"]
```

### 三条入口证据表

| 入口 | 生产实际经过对象 | 是否进入统一队列 | 代码出处 |
|---|---|---|---|
| 手动采集 | `CollectionState.collectEndpoint` / `collectSource` → `_trackTask` → `queue==null` 分支 → `CollectionService` | ❌ 否。`collectEndpoint` 显式 `useQueue: false`；`main.dart:45` 创建 `CollectionState()` 未注入 `orchestrator` | `lib/providers/collection_state.dart:126-154,158-191,209-243`；`lib/main.dart:45` |
| 订阅调度 | `SchedulerHost._tick` → `createSubscriptionScheduler(db)` → `SubscriptionScheduler._execute` → `runner(context)` | ❌ 否。调度器 `orchestrator` 为 null 走直接执行分支 | `lib/widgets/scheduler_host.dart:111-120`；`lib/services/scheduling/subscription_scheduler.dart:260-300` |
| Agent 搜索批次 | `AgentTaskState.startSearch` → `_orchestrator` getter → `createAgentOrchestrator(...)` → `run()` | ❌ 否。且 getter 每次新建实例，`cancelCurrent` 取到不同实例 | `lib/providers/agent_task_state.dart:55-57,89-131`；`lib/services/agents/agent_factory.dart:13-41` |
| 统一队列（仅测试使用） | `QueueSchedulingBridge` → `TaskOrchestrator` → `TaskQueue` | ✅ 仅 `test/scheduler_queue_test.dart` 构造 | `lib/services/scheduling/queue_scheduling_bridge.dart:40-148`；`grep -rn QueueSchedulingBridge` 仅命中该类与测试 |

`TaskType` 共 4 个：`sourceCollection`、`subscriptionCollection`、`editorialCompile`、`agentSearchBatch`（`lib/models/task/task_record.dart:6-19`）。
`QueueSchedulingBridge._registerHandlers` 只注册前 2 个；`TaskExecutor.execute` 对未注册类型返回 `validationError` 明确失败（`lib/services/task/task_executor.dart:48-55`），无需新增未知类型静默放行。

### 复用点与数据库影响

- 复用：`DatabaseService.instance`、`TaskRepository`、`TaskQueue`、`TaskExecutor`、`TaskOrchestrator`、`QueueSchedulingBridge`、`ScheduledCollectionRunner`、`AgentOrchestrator`、`AgentRepository`、`BudgetReservationService`、`TaskRecoveryService`、`CancellableContentFetcher`。
- 数据库影响：**无迁移、无表结构变更**。P9.0 只改变依赖组装与任务投递路径，复用既有 `task_records` / `agent_batches` / `scheduled_task_runs` 表。
- 安全影响：不降低 `UrlSecurityPolicy` / `SafeContentFetcher` 约束；桥接继续用 `CancellableContentFetcher` 传播取消信号。

### P9.0 测试计划（先补测试再实现）

1. **Composition Root 测试**：验证生产组装只创建 1 个 `TaskQueue`、1 个 `TaskExecutor`、1 个 `TaskOrchestrator`；`SchedulerHost` 的 scheduler 与 Bridge 持有同一实例。
2. **生产路由集成测试**：从 `CollectionState.collectEndpoint` / `collectSource`、`SubscriptionScheduler.runDue`、`AgentTaskState.startSearch` 三条命令发起，断言 `TaskRepository` 中产生对应 `taskId` 与 `TaskType`，且业务 handler 被调用。
3. **全类型注册测试**：4 个 `TaskType` 均有 handler（含 `agentSearchBatch`），未注册类型 `TaskExecutor.supports` 返回 false 且 `execute` 返回明确失败。
4. **无旁路静态断言**：测试或脚本核对 `CollectionState._trackTask` 不含 `queue == null` 直接执行分支。
5. **生命周期隔离测试**：销毁首页/任务页不会 dispose 应用级队列；冷启动 `TaskRecoveryService` 能识别遗留任务。

### 严格停止条件核对

- 主分支基线 `229d83f` 与计划基线 `ea423cf` 仅差本路线图文档 → 未触发。
- 已有同职责实现：`TaskOrchestrator` / `TaskQueue` / `QueueSchedulingBridge` 已存在，本阶段只做生产组装与补齐路由，不重复创建 → 未触发。
- 无历史迁移修改、无状态枚举改名、无安全降级 → 未触发。

### P9.0 阶段报告（已完成）

阶段：P9.0 生产依赖组装与统一任务入口
基线 commit：`229d83f`
本次目标：建立唯一 Composition Root，让手动采集、订阅调度、Agent 搜索三条生产入口全部进入同一个 TaskOrchestrator / TaskQueue / TaskRepository，删除 queue 缺失时的直接执行回退。

修改文件（逐项列出）：
- `lib/main.dart`：`main()` 初始化 `AppDependencies` 并注入 `Provider<AppDependencies>.value`；`CollectionState` / `AgentTaskState` 接收应用级 orchestrator；`SchedulerHost` 注入 `bridge.scheduler`。
- `lib/providers/collection_state.dart`：orchestrator 改为必填；删除 `useQueue` 与 `_trackTask` 的 `queue == null` 直接执行分支；采集前反查 subscriptionId；队列结果适配为既有 `CollectionRunResult` / `List<CollectionRunResult>`。
- `lib/providers/agent_task_state.dart`：不再自建 `AgentOrchestrator`；`startSearch` 提交 `TaskType.agentSearchBatch` 命令；`cancelCurrent` 经同一 orchestrator 取消；`recoverInterrupted` 通过注入回调执行。
- `lib/services/scheduling/queue_scheduling_bridge.dart`：新增 `agentSearchBatch` 处理器路由，注入 `AgentOrchestrator`；`sourceCollection` 支持 `endpointId` 单入口语义；保留 `CancellableContentFetcher` 取消传播。
- `lib/services/scheduling/scheduled_collection_runner.dart`：`run()` 增加可选 `endpointId` 过滤参数。
- `lib/services/task/task_executor.dart`：构造函数防御性拷贝 handlers map，避免注册时修改不可变 map。
- `lib/screens/subscription_management_screen.dart`：手动「立即执行」复用 `AppDependencies.bridge.scheduler`，不再自建无队列调度器。
- `lib/widgets/scheduler_host.dart`：默认调度器来自 `AppDependencies.bridge.scheduler`，缺失注入时 fail-fast，不再自建直连调度器。
- `test/agent_task_ui_test.dart`、`test/p8_ui_test.dart`、`test/widget_test.dart`：适配必填 orchestrator / dependencies 注入；新增测试内真实 SQLite 与 SharedPreferences mock。
- `test/p9_composition_root_test.dart`（新增）：Composition Root 唯一性、三入口统一入队与落库、无旁路静态断言、未注册类型明确失败。

复用的现有实现：`DatabaseService`、`TaskRepository`、`TaskQueue`、`TaskExecutor`、`TaskOrchestrator`、`QueueSchedulingBridge`、`SubscriptionScheduler`、`ScheduledCollectionRunner`、`AgentOrchestrator`、`AgentRepository`、`BudgetReservationService`、`TaskRecoveryService`、`CancellableContentFetcher`、`UrlSecurityPolicy`。
新增模块：`lib/app/app_dependencies.dart`（Composition Root）。
删除/替换的旧路径：`CollectionState._trackTask` 的 `queue == null` 分支、`AgentTaskState._orchestrator` 每次新建实例、`SchedulerHost` 与 `SubscriptionManagementScreen` 自建无队列调度器。
数据库迁移：无，`kDbVersion` 仍为 14，未修改历史迁移。
安全影响：无降级；采集继续走 `CancellableContentFetcher` + `SafeContentFetcher` + `UrlSecurityPolicy`，Agent 批次取消信号通过队列 Token 传入 `externalToken`。

测试命令：
- `flutter analyze`
- `flutter test`（全量）
- `flutter test test/p9_composition_root_test.dart`
测试结果：`flutter analyze` 无问题；全量 `flutter test` 192 通过 / 0 失败；P9.0 组合根测试 4/4 通过。
CI workflow 链接：无（本次仅本地验证，未触发 GitHub Actions）。
UI 尺寸/字体矩阵：本阶段不涉及 UI 变更；按方案 §0 实施原则，UI 整改排在 P9.4/P9.5。

未完成项与残余风险：
1. `AgentTaskState.updateConfig()` 保存新配置后，Composition Root 已创建的 `AgentOrchestrator` 仍持有启动配置；P9.1 需补配置热更新或重建策略。
2. `TaskType.editorialCompile` 目前无生产投递，未注册处理器由 `TaskExecutor` 明确判失败；不伪造处理器，P9.1/P9.4 按实际接入情况注册。
3. 启动时仅调用 `recoverInterrupted()`，按 TaskType 的完整恢复策略、状态机、close/drain/dispose 与超时取消传播属于 P9.1。
4. `test/widget_test.dart` 结束后 `AppState.bootstrap()` 异步继续，存在开发期「已 dispose 后 notifyListeners」断言输出（既有问题，未阻断测试）。
5. UI 在真实设备尺寸下的溢出/信息密度问题尚未整改，按方案严格顺序进入 P9.4/P9.5 处理。

风险与下一阶段阻塞：P9.0 验收通过，可进入 P9.1 任务生命周期、取消、超时、重试与恢复。

---

## P9.1：任务生命周期、取消、超时、重试与恢复

### P9.1-A 现状调用图（修改前，不改代码）

```text
TaskCommand
  └─ TaskOrchestrator.submit/submitAndWait
       └─ TaskQueue.enqueue → _pending → _pump → _run
            ├─ TaskExecutor.execute
            │    └─ handler(...).timeout(command.timeout, onTimeout: throw TaskTimeoutException)
            │         └─ [缺口1] Future.timeout 只丢弃等待，底层 Future 继续运行并可能写库
            ├─ [缺口2] repository?.upsert(...) 多处未 await（cancel / _pump / _run 内）
            ├─ [缺口3] 无 close / drain / dispose 契约；clearInMemory 只清内存并 cancel Token
            └─ 重试：kind.retryable && attempt < maxAttempts
                 └─ [缺口4] 超时未确认底层停止就立即退避重试，可能与旧执行并发写

取消传播链：
  TaskQueue.cancel → TaskCancellationToken.cancel()
    ├─ QueueSchedulingBridge.CancellableContentFetcher：只在 fetch 前后检查 token
    ├─ ResultIngestionService._CancellableFetcher：只在 fetch 前后检查 token
    └─ [缺口5] SafeContentFetcher / RssSearchProvider 未把 Token 映射为 Dio CancelToken，
               在途 HTTP 请求不会被中止，Token 也无「取消原因」「停止确认」语义

恢复链：
  AppDependencies.initialize → TaskRecoveryService.recover()
    └─ repository.markInterrupted() 无条件把 pending/queued/running 全标 interrupted
         └─ [缺口6] 无按 TaskType 的策略，无幂等重入；retryableCommands 丢失 payload
```

证据出处：
- `lib/services/task/task_executor.dart:57-64`（`Future.timeout`）、`:74-81`
- `lib/services/task/task_queue.dart:134,205,292,304,342`（未 await 的 `upsert`）、`:279-348`（重试与终态）
- `lib/services/task/task_recovery_service.dart:21-51`（无条件标记与恢复）
- `lib/core/task/task_cancellation.dart:12-61`（无原因、无停止确认）
- `lib/services/scheduling/queue_scheduling_bridge.dart:22-39`（取消只在请求前后检查）
- `lib/services/agents/result_ingestion_service.dart:203-220`（同上，重复实现）
- `lib/services/collectors/collector_interface.dart:89-169`、`lib/services/search/adapters/rss_search_provider.dart:59-83`（未接 CancelToken）
- `lib/services/db_migrations.dart:414-439`（`task_records.status` 有 CHECK 约束，仅 8 个值）

### 复用点、数据库影响与测试计划

- 复用：`TaskCancellationToken`、`TaskCommand` / `TaskRecord`、`TaskRepository`、`TaskQueue`、`TaskExecutor`、`TaskRecoveryService`、`QueueSchedulingBridge`、`CancellableContentFetcher`、`SafeContentFetcher`、`RssSearchProvider`、`AgentOrchestrator`、`AppDependencies`。
- 数据库影响：**无迁移、无表结构变更、不改历史 SQL**。表 `task_records.status` 的 CHECK 约束只接受 8 个既有值，因此 `cancel_requested` / `timeout_requested` / `timed_out` / `needs_review` 作为内存态状态机与 `TaskStatus` 枚举扩展，`TaskRecord.toMap()` 落库时映射回兼容值（见 §3.5「状态映射」），旧数据 100% 可读。
- 安全影响：不降低 `UrlSecurityPolicy`；仅新增取消信号到 Dio `CancelToken` 的映射，fail-closed 校验不变。

P9.1 测试计划（先补测试再实现，新增 `test/p9_task_lifecycle_test.dart`）：
1. 状态机合法/非法迁移与持久化映射测试（含旧库 8 值读取）。
2. 真实 Mock `HttpClientAdapter` 观察 `cancelFuture` / `CancelToken` 中止：取消在途 HTTP 请求后不再写入文章。
3. 超时后底层未确认停止 → 不盲目并发重试，终态标注「结果未知」。
4. 重复幂等键提交在真实 SQLite 下不产生重复文章、批次或预算扣减。
5. 所有状态写入 await 且顺序可证明；持久化异常进入可观测日志。
6. `close` / `drain` / `dispose` 行为测试（拒绝新任务、排空上限、Timer 释放）。
7. 重启恢复按 `TaskType` 策略：可安全恢复任务重入队，不可安全重放任务转 `needs_review`；恢复幂等重入。
8. 取消单个 Worker / 批次不误伤其他 Worker 与批次。

### 严格停止条件核对

- 主分支基线 `229d83f`，与计划基线一致；无历史迁移修改；无状态字段改名；无安全降级；无功能删除 → 未触发。

### P9.1 阶段报告（已完成）

阶段：P9.1 任务生命周期、取消、超时、重试与恢复
基线 commit：`229d83f`
本次目标：建立可验证的任务状态机，取消/超时区分「已请求」与「底层确认停止」，超时不盲目并发重试，所有状态写入 await，按 TaskType 安全恢复，补齐 close/drain/dispose 契约。

修改文件（逐项列出）：
- `lib/core/task/task_cancellation.dart`：新增 `TaskCancelReason`、取消原因、`stopConfirmed` / `confirmStopped()` / `removeListener()`。
- `lib/core/task/task_state_machine.dart`（新增）：`TaskStateMachine` 合法迁移表、`isSettled` / `isStopPending` 与持久化映射校验。
- `lib/core/task/dio_cancellation.dart`（新增）：`DioCancellationHandle` 将统一 Token 映射为 Dio `CancelToken`。
- `lib/models/task/task_record.dart`：`TaskStatus` 扩展 `cancel_requested` / `timeout_requested` / `timed_out` / `needs_review` 内存态值，`persistenceValue` 映射回 v11 CHECK 约束允许的 8 个值；`TaskRecord` 增加内存态 `attemptId` / `payload`。
- `lib/services/task/task_executor.dart`：用取消/超时信号竞速 + `timeoutGrace` 宽限等待替代 `Future.timeout()`；区分 `cancelled` / `cancel_requested` / `timedOut` / `timeout_requested` 与 `stopConfirmed`。
- `lib/services/task/task_queue.dart`：所有持久化写入走 `_persistChain` 串行化并 await，异常计数 `persistenceErrorCount` + `AppLog.fail`；每次尝试独立 `attemptId`；未确认停止的超时/取消禁止重试并转 `needsReview`；实现 `close` / `drain(timeout)` / `dispose`；`cancel` / `cancelSubscription` 改异步并 await 落库。
- `lib/services/task/task_recovery_service.dart`：按 `TaskType` 注册恢复策略（`requeue` / `needsReview` / `discard`），幂等重入保护，仅安全任务重入队。
- `lib/services/task/task_orchestrator.dart`：透传 `cancel(reason)`、`close` / `drain` / `dispose`。
- `lib/services/repositories/task_repository.dart`：新增 `listActive()` 供按类型恢复。
- `lib/services/collectors/cancellable_content_fetcher.dart`（新增）：统一取消装饰器，取代两处重复的「仅请求前后检查」实现。
- `lib/services/collectors/collector_interface.dart`：`ContentFetcher.fetch` 增加可选 `token`；`SafeContentFetcher` 映射 CancelToken，流式读取与 DioException.cancel 时 `confirmStopped()`。
- `lib/services/collectors/collection_service.dart`：`_BudgetedFetcher` 透传 token，间隔等待改用可取消 `token.delay`。
- `lib/services/agents/result_ingestion_service.dart`：改用统一 `CancellableContentFetcher`，删除私有重复实现；Worker 全部退出后确认停止。
- `lib/services/search/adapters/rss_search_provider.dart`：搜索请求映射 CancelToken 并确认停止。
- `lib/services/agents/agent_orchestrator.dart`：新增 `reconfigure()` 配置热更新（同实例生效，不丢 Token 注册表）；取消分支释放预算并确认停止。
- `lib/services/scheduling/queue_scheduling_bridge.dart`：改用统一 `CancellableContentFetcher`。
- `lib/services/task/collection_task_handlers.dart`：改用统一 `CancellableContentFetcher`。
- `lib/providers/agent_task_state.dart`、`lib/main.dart`：`updateConfig()` 同步调用 `AgentOrchestrator.reconfigure()`。
- `lib/providers/collection_state.dart`：`cancelTask` / `cancelAll` 适配异步队列取消。
- `test/p9_task_lifecycle_test.dart`（新增）：11 项生命周期专项测试；适配 `test/task_queue_test.dart`、`test/scheduler_queue_test.dart`、`test/agent_search_test.dart`、`test/collector_test.dart` 的新接口与恢复策略。

复用的现有实现：`TaskCancellationToken`、`TaskCommand` / `TaskRecord`、`TaskRepository`、`TaskQueue`、`TaskExecutor`、`TaskRecoveryService`、`QueueSchedulingBridge`、`CancellableContentFetcher`、`SafeContentFetcher`、`RssSearchProvider`、`AgentOrchestrator`、`AppDependencies`。
新增模块：`lib/core/task/task_state_machine.dart`、`lib/core/task/dio_cancellation.dart`、`lib/services/collectors/cancellable_content_fetcher.dart`。
删除/替换的旧路径：`QueueSchedulingBridge.CancellableContentFetcher`、`ResultIngestionService._CancellableFetcher`、`TaskQueue` 中未 await 的 `repository?.upsert`、`TaskExecutor` 的 `Future.timeout()` 超时实现、`TaskRecoveryService` 的无条件 `markInterrupted` 重放。
数据库迁移：无，`kDbVersion` 仍为 14；`task_records.status` 的 CHECK 约束与历史 SQL 未改动，细分状态仅内存表达并映射回 8 个兼容值。
安全影响：无降级；`UrlSecurityPolicy` 与 fail-closed 校验不变，仅新增取消信号到 Dio CancelToken 的传递。

测试命令：
- `flutter analyze`
- `flutter test test/p9_task_lifecycle_test.dart`
- `flutter test`（全量）
测试结果：`flutter analyze` 无问题；P9.1 专项 11/11 通过；全量 `flutter test` 203 通过 / 0 失败。
CI workflow 链接：无（本次仅本地验证）。
UI 尺寸/字体矩阵：本阶段不涉及 UI 变更；按方案 §0 顺序，UI 整改排在 P9.4/P9.5。

未完成项与残余风险：
1. 讨论「任务显示为 cancelled 或 timeout 时底层是否仍执行」：目前通过 `stopConfirmed` 与 `needsReview` 表达并测试；但持久化层只保留兼容值，重启后从 DB 读取的 `failed` / `interrupted` 无法区分「结果未知」与原发失败，细分状态在冷启动后由恢复策略重新解释。
2. `TaskType.editorialCompile` 仍无生产投递，恢复策略默认 `needsReview`，未伪造处理器。
3. Flutter 平台生命周期边界未写入 README；应用被系统强杀时无法保证后台任务继续，文档说明留待 P9.2/P9.6。
4. 原生层 DNS Rebinding 的连接级 IP pinning 限制同 P3.1-A，未变化。

风险与下一阶段阻塞：P9.1 验收通过，可进入 **P9.2 数据库一致性、备份恢复与数据保留**（DB 迁移镜像一致性也在该阶段处理）。

---

## P9.2-A：迁移 SQL 镜像一致性（已完成）

阶段：P9.2 第一步 —— `db/migrations.sql` 镜像一致性
基线：P9.1 工作区（commit `229d83f` 之后，尚未提交 P9.0/P9.1 改动）

现状问题（核对结果）：
1. `db/migrations.sql` 只同步到 v10，缺失 v11–v14 共 44 条语句。
2. v5 的 6 条 `ALTER TABLE domain_whitelist ADD COLUMN ...` 在镜像中完全漏写，导致 v5 之后升级的镜像与运行时不一致。
3. v2 镜像多出 5 个运行时从不创建的索引（`idx_ratings_report` 等），v3 又混入了仅在运行时探测创建的 FTS5 参考 DDL，镜像无版本边界、无法机器校验。

实施方案：
- 事实源不变：`lib/services/db_migrations.dart` 的 `kMigrations` 与 `kDbVersion=14` 为唯一运行时事实源，历史迁移一字未改。
- 镜像文件引入可机读版本块标记 `-- @MIGRATION_VERSION <n>` / `-- @END_MIGRATION_VERSION`，每块内逐条对应 `kMigrations[n]`（顺序一致）；非迁移参考说明（FTS5、保留天数、默认白名单、历史索引说明）整体移入块外注释附录，不参与校验。
- 新增纯 Dart 校验器 `lib/services/db_migration_mirror.dart`：注释/空白/末尾分号规范化、感知单引号的语句切分、版本块解析、逐版本逐语句 diff、块外可执行 SQL 检测、历史迁移 SHA-256 指纹冻结（v1–v10）。
- 新增离线校验工具 `tool/verify_db_mirror.dart`（`--checksums` / `--summary`），供 `flutter test` 环境异常时降级使用。
- 新增 `test/db_migration_mirror_test.dart`：版本对齐、逐语句一致、历史指纹冻结、校验器负例、空库 v1→v14 与旧库 v10→v14 真实 SQLite 结构/索引/外键比对。

修改文件：
- `db/migrations.sql`：重写为 v1→v14 严格镜像（765 行，95 条语句），补齐 v5 漏列与 v11–v14，移除运行时不存在的索引与块外可执行 FTS DDL。
- `lib/services/db_migrations.dart`：仅在文件末尾追加镜像元信息 `kMigrationSqlMirrorPath` / `kMigrationMirrorVersion`，不触碰任何历史迁移条目。
- `lib/services/db_migration_mirror.dart`（新增）：镜像解析与一致性校验器。
- `tool/verify_db_mirror.dart`（新增）：纯 Dart 离线校验工具。
- `test/db_migration_mirror_test.dart`（新增）：7 项镜像一致性测试。

验证结果：
- `dart run tool/verify_db_mirror.dart`：OK，v1–v14 逐版本逐语句一致，历史迁移未改写。
- `flutter test test/db_migration_mirror_test.dart`：7/7 通过。
- `flutter analyze`：No issues found。
- `flutter test`（全量）：210 通过 / 0 失败。

维护约定：后续新增迁移版本时，须同步追加 `db/migrations.sql` 对应版本块，并运行 `dart run tool/verify_db_mirror.dart` 与 `flutter test test/db_migration_mirror_test.dart`；v1–v10 的冻结指纹禁止变更。

P9.2 剩余项（未开始）：备份格式规范与 checksum、merge import 与 full restore 拆分、一致性快照导出、预备份与失败回滚、数据保留矩阵与清理保护。

---

## P9.2-B：备份恢复与数据保留（已完成，§4.8 十条验收全部通过）

阶段：P9.2 第二步 —— 按路线图 §4.8 逐条实现并验证 10 条验收标准
数据库迁移：无，`kDbVersion` 仍为 14，历史迁移与镜像均未改动。

现状问题（核对结果）：
1. 旧 `exportBackupJson()` 逐表读取，无事务快照、无版本/格式清单、无 checksum。
2. 旧 `importBackupJson()` 只做 replace 写入，不清理备份中不存在的旧记录，却命名为「恢复」；无预备份、无失败回滚、无外键顺序计算。
3. `_backupTables` 缺少 v1–v4 的 6 张用户资产表（`user_keywords`/`user_feedback`/`domain_whitelist`/`report_ratings`/`keyword_suggestions`/`report_response_cache`），备份会静默丢失用户资产。
4. `exportReportsJson()` 使用了不存在的列 `date DESC`（实际为 `report_date`），必然报错。
5. `preview()` / `cleanup()` 未区分用户资产与可再生数据，也未保护事件/日报/收藏引用的文章与日报。

实现模块：
- `lib/services/maintenance/backup_manifest.dart`（新增）：备份格式规范 v2（`format` / `formatVersion` / `schemaVersion` / `appVersion` / `exportedAt` / `checksumAlgorithm` / `checksumEncoding` / `checksumSpec` / `checksum` / `rowCounts` / `tables`）、递归 key 排序无空白的 `canonicalJsonEncode`、SHA-256 hex checksum、`validateBackup()` 预校验（格式/版本/列结构/checksum/行数一致性）。
- `lib/services/maintenance/retention_policy.dart`（新增）：覆盖全库 34 张表的保留矩阵（用户资产、可再生但有价值、可再生、审计、财务/审计、结构化用户内容），以及日报/文章引用保护 SQL。
- `lib/services/maintenance/data_maintenance_service.dart`（重写）：
  - 导出：单 SQLite 事务读快照 + 立即建立快照点 + 清单与 checksum + 进程内串行化，覆盖全部 34 张表；修复 `exportReportsJson()` 排序列。
  - 合并导入 `mergeImport()`：按主键判断新增/更新/跳过，支持 `replace`/`ignore` 冲突策略，不删除任何旧记录，返回 `RestoreReport` 明确展示合并语义。
  - 完整恢复 `fullRestore()`：校验 → 自动预备份（可注入 sink 或落盘 `${db.path}.pre_restore_*.json`）→ 单事务按 `PRAGMA foreign_key_list` 拓扑逆序清空、正序写入 → 逐表行数校验 + `foreign_key_check` + `integrity_check` → 成功才提交；任一失败自动回滚且原数据完整保留。
  - 清理：`preview()` 提供 dry-run 分类统计与受保护计数；`cleanup()` 先固定清理前受保护文章集合，保证预览与实删一致；排除在途任务、预算与费用台账；保护收藏/反馈/编译引用的日报与事件/手工分类/日报引用的文章。
- `lib/providers/data_management_state.dart` / `lib/screens/settings/data_management_screen.dart`：明确区分「合并导入（保留旧数据）」与「完整恢复（覆盖并预备份）」两个入口，展示 dry-run 分类、受保护统计与 `RestoreReport.summary`。

新增/更新测试：
- `test/p9_data_reliability_test.dart`（新增，8 项）：全库表覆盖、清单与 checksum、真实 SQLite 导出→校验→完整恢复→关系校验、外键悬空回滚、Merge Import 与冲突策略、双连接并发写入一致性快照、损坏/篡改/未知版本/未知列拒绝、清理引用保护与 dry-run 确认。
- `test/p9_data_maintenance_ui_test.dart`（新增，2 项）：Provider 合并/完整语义与 UI dry-run/受保护/恢复入口展示。
- `test/p8_productization_test.dart`：适配新备份格式断言（formatVersion=2 / checksum）；`test/p8_ui_test.dart` 不受影响。

§4.8 十条验收逐条核对：
1. 运行时迁移 v1–v14 与 SQL 镜像逐版本一致，自动校验加入测试 → `test/db_migration_mirror_test.dart` + `tool/verify_db_mirror.dart` ✅
2. 不修改任何历史迁移；空库可升级到最新版本 → v1–v10 冻结 SHA-256 指纹 + 空库 v1→v14 真实 SQLite 测试 ✅
3. 真实 SQLite 导出→校验→完整恢复→关系校验闭环 → `fullRestore` 逐表行数 + `foreign_key_check` + `integrity_check` ✅
4. Merge Import 不删除备份中不存在的旧记录并明确展示合并语义 → `RestoreReport.summary` + UI 文案 ✅
5. Full Restore 移除旧记录，仅完整校验成功后切换 → 单事务提交策略 ✅
6. 恢复失败时原数据库数据完整保留 → 外键悬空合法 checksum 备份回滚测试 ✅
7. 导出过程中并发写入不产生跨表不一致快照 → 双连接并发 20 轮父子成对写入 + 5 次快照校验 ✅
8. 备份损坏、checksum 错误、未知 schemaVersion 均明确拒绝 → 5 类负向测试 ✅
9. 清理不删除仍被日报、事件、收藏或其他用户资产引用的数据 → 4 篇过期文章 / 3 份过期日报保护矩阵测试 ✅
10. 数据清理有 dry-run 统计和确认步骤 → `MaintenancePreview.byCategory` / `protected*` / `confirm` 强制校验 + UI 展示 ✅

验证结果：
- `dart run tool/verify_db_mirror.dart`：OK
- `flutter analyze`：No issues found
- `flutter test`（全量）：**220 通过 / 0 失败**（P9.2-A 后为 210）

残余风险与说明：
1. 完整恢复采用单 SQLite 事务而非临时数据库文件替换，避免文件锁处理；预备份为 JSON 逻辑快照（非原始 DB 文件），大库时恢复耗时随行数线性增长。
2. 旧格式 `daily_news_backup_v1`（无 checksum）明确拒绝恢复，需用户用当前版本重新导出。
3. 低于当前 `schemaVersion` 的备份允许导入（缺失的新列由 SQLite 默认值补齐），高于 `kDbVersion` 明确拒绝。
4. 任务系统暂停与重启联动（§4.6 第 3/9 步）尚未接入 fullRestore；当前由单事务保证原子性，但 UI 层未在恢复期间冻结后台任务写入，后续与 P9.1 任务生命周期整合。
