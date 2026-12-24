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
