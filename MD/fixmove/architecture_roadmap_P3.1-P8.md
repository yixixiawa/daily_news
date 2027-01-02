# daily_news 架构整改与能力演进方案（P3.1–P8）

> 文档性质：架构整改 / Agent 新闻搜索 / 分类与内容编译实施基线  
> 目标仓库：`yixixiawa/daily_news`  
> 适用范围：Flutter 客户端、Dart 业务服务、SQLite 本地数据层  
> 规划阶段：P3.1–P8  
> 状态：方案已对齐至 `f01d9bd` 与本地工作区现状；P4 主体在**本地未提交工作区**已实现，主分支代码仍停在 `ac874c1`。本文代表方案，不代表所列功能全部完成  
> 基线核对（2026-12-31）：`git pull` 后 HEAD 为 `f01d9bd`（仅新增本路线图文档）；主分支代码基线为 `ac874c1`（P3 多信息源订阅调度，迁移 v1–v9）；本地未提交工作区已含 P4 实现（迁移 v10）。实施前必须再次检查主分支与工作区，若已有更新，以实际代码和迁移版本为准。

---

## 0. 总体目标与实施原则

### 0.1 目标

在不推翻现有 P0–P3 架构的前提下，将 daily_news 从“信息源采集 + 关键词驱动 AI 日报”演进为：

**多来源发现 → 受控并发搜索 → 安全采集正文 → 文章去重与事件聚合 → 多标签分类 → AI 结构化编译 → 可检索、可订阅、可追溯的新闻产品。**

本方案覆盖：

- P3.1：采集安全、统一任务执行、并发和预算治理。
- P4：真实文章驱动的 Editorial Pipeline。
- P5：分类体系、分类关系、分类管理和筛选。
- P6：多 Agent 搜索编排、Worker、SearchProvider 和任务生命周期。
- P7：多 Agent 结果融合、跨来源去重、事件聚合、质量排序。
- P8：面向用户的 Agent / 分类 / 订阅 / 运行监控能力完善。

### 0.2 不可违反的架构原则

1. **Agent 不直接写入核心文章表。** Agent 只产生结构化搜索候选结果；URL 安全检查、正文下载、解析和文章持久化统一交给受控服务。
2. **搜索摘要不等于新闻正文。** 搜索结果只作为发现线索；最终摘要必须基于已采集正文，并标记正文缺失或提取失败。
3. **所有并发任务共享预算治理。** 不允许每个 Agent 各自复制一份完整任务预算。
4. **任务、文章、事件、分类、日报是不同实体。** 不把它们塞进同一张表或若干 JSON 字段。
5. **任务可追踪、可取消、可恢复。** 运行状态不能只存在 Provider 的内存变量中。
6. **外部输入一律不可信。** 搜索结果、网页正文、RSS 描述和 Agent 输出都可能包含 Prompt Injection 或恶意 URL。
7. **优先异步 I/O，不滥用 Isolate。** 多个搜索 API / LLM 请求主要是网络 I/O 并发，先用有界异步任务队列；只有 CPU 密集解析导致 UI 卡顿时再评估 Isolate。
8. **历史迁移不可修改。** 主分支迁移为 v1–v9，本地工作区已追加 v10；任何已落地迁移必须保持原样，只能追加 v11 及之后的迁移。
9. **不做无目标的大规模重构。** 旧模块按功能边界渐进迁移，新功能优先使用新服务和 Repository。
10. **部分成功是合法结果。** 某个 Worker 失败不能抹掉其他 Worker 已经取得的有效结果。

### 0.3 当前代码基线与已知约束

已于 2026-12-31 拉取 `f01d9bd` 并核对本地工作区。下表「现状」以**本地工作区实际代码**为准（括号内标注与主分支 `ac874c1` 的差异）：

| 当前模块 / 文件 | 现状 | 本方案处理方式 |
|---|---|---|
| `lib/services/collectors/collector_interface.dart` | 有 `ContentFetcher`、`SafeContentFetcher`，限制响应体、超时并关闭自动重定向；`_dio` 为裸 `Dio()`，未挂白名单拦截器，仅做 `SourceDetector.requireSafeUrl` 结构校验（`:73`） | 保留接口，按 §2.6.1 补全 DNS/IP、重定向与 fail-closed 安全边界 |
| `lib/services/collectors/collection_service.dart` | 负责来源入口采集、规则过滤、预算和文章保存；Sitemap 子页面逐条 `await` 提取（`:211`） | 保留采集职责；逐步接入统一任务执行器 |
| `lib/providers/collection_state.dart` | `_guard()` 以单个 `_running` 阻止并发操作，`collectSource` 逐入口 `await`（`:141,176`） | 移除全局单任务门闩语义，改为任务列表和任务 ID 管理 |
| `lib/services/policies/resource_budget_manager.dart` | 有预算快照、额度预留和 `_budgetLocks` 静态 Map 锁（`:59,321`） | 扩展为批次级共享预算和数据库事务原子预留；静态 Map 锁不得作为最终一致性边界 |
| `lib/services/scheduling/subscription_scheduler.dart` | `runDue()` 认领时间槽后仍直接执行采集，持有 `_withLock()`（`:117,315`） | 调度器只负责发现/认领任务，实际执行交给统一队列 |
| `lib/services/ai_service.dart` | **工作区已改**：`generateDailyReportStream()`（`:64`）已是 `EditorialEngine.compile()` 流式门面，含重试、离线兜底；主分支仍为关键词直出 Prompt | P4 兼容门面已落地，后续收敛到 EditorialService，不再新增关键词直出逻辑 |
| `lib/services/editorial/editorial_engine.dart` | **工作区新增**（837 行）：真实文章 → 规则筛选 → `ArticleDeduplicator` → `ArticleRanker` → `PromptBuilder` → 模型 → `EditorialValidator` → `DailyReport` + `EditorialRun`；缓存键含订阅/模板/规则/预算/文章指纹 | 作为 P4 事实基线；与 §3.5 的字段/Schema 偏差见 §3.7 对齐决策 |
| `lib/services/db_migrations.dart` | **工作区已到 v10**（`:413`），v10 含 `editorial_templates`、`editorial_runs`、`daily_reports` 三个关联列；主分支仍为 v1–v9 | 后续新增迁移从 v11 起，不回写 v1–v10 |
| `raw_articles` / `article_sources` | 原始文章与来源关联分离 | 继续作为文章事实层，不把 Agent 结果直接写入此表 |

> 代码基线可能随主分支更新而变化。执行每个阶段前，Agent 必须先核对文件是否仍存在、类名和职责是否改变；不得因为本方案中的路径与当前仓库不同就盲目创建重复类。**特别注意**：P4 代码目前只存在于本地未提交工作区，切换分支或 `git checkout` 前需先确认其去向。

---

## 1. 目标架构与模块边界

### 1.1 目标数据流

```text
用户搜索 / 分类订阅 / 定时任务
             |
             v
       TaskCommand / Task API
             |
             v
      Task Orchestrator
             |
      +------+------+
      |             |
      v             v
普通来源采集      Agent Search Orchestrator
      |             |
      |        +----+----+----+
      |        |    |    |    |
      |       W-A  W-B  W-C  W-N
      |        |    |    |    |
      |        +----+----+----+
      |             |
      |       SearchProvider
      |             |
      +-------> Search Candidates
                    |
                    v
           Candidate Validator
                    |
                    v
          Safe Content Fetcher
                    |
                    v
              raw_articles
                    |
                    v
            Editorial Pipeline
                    |
       +------------+-------------+
       |            |             |
       v            v             v
   去重/事件      分类器       质量排序
       |            |             |
       +------------+-------------+
                    |
                    v
          Editorial / Report Composer
                    |
                    v
        daily_reports / 新闻列表 / 分类页
```

### 1.2 模块职责矩阵

| 模块 | 负责 | 不负责 |
|---|---|---|
| UI / Screens | 输入搜索需求、配置分类、展示任务与新闻 | 不直接调用 HTTP / LLM，不拼 SQL |
| State / ViewModel | 页面状态、任务订阅、命令触发、分页筛选 | 不实现队列、重试、去重算法 |
| Task Orchestrator | 创建批次、状态推进、取消协调、阶段衔接 | 不解析网页正文，不实现搜索 API |
| Task Queue / Executor | 并发上限、优先级、运行槽、取消信号、重试调度 | 不决定新闻分类和内容质量 |
| Agent Orchestrator | 搜索计划拆分、Worker 分配、结果收集、部分成功 | 不绕过预算、不直接写 raw_articles |
| Agent Worker | 执行一个明确的搜索子任务并返回结构化结果 | 不自行创建无限任务、不直接写数据库 |
| SearchProvider | 对接一个搜索服务并标准化返回 | 不做最终正文抓取和 AI 新闻编译 |
| Candidate Validator | URL 规范化、安全策略、候选去重、时间与域名校验 | 不信任 Agent 声称的来源真实性 |
| Collector | 下载、解析真实正文并保存文章 | 不负责 Agent 任务拆分 |
| Editorial Pipeline | 质量检查、文章去重、事件聚合、分类、摘要和日报编译 | 不负责调度搜索供应商 |
| Repository | SQL、事务、映射和持久化 | 不承载业务编排 |
| Budget Manager | 额度预留、消费记录、预算快照、成本统计 | 不决定业务优先级 |
| Security Service | URL / 域名 / DNS / 重定向安全策略 | 不允许业务模块自行降级放行 |

### 1.3 推荐目录（目标态）

目录是职责建议，不要求一次性搬迁旧文件。新增代码优先遵循：

```text
lib/
├── core/
│   ├── errors/
│   ├── task/
│   └── utils/
├── models/
│   ├── task/
│   ├── agent/
│   ├── search/
│   ├── editorial/
│   └── category/
├── providers/
│   ├── task_state.dart
│   ├── agent_task_state.dart
│   ├── news_state.dart
│   └── category_state.dart
├── services/
│   ├── task/
│   │   ├── task_orchestrator.dart
│   │   ├── task_queue.dart
│   │   ├── task_executor.dart
│   │   ├── task_cancellation.dart
│   │   └── task_recovery_service.dart
│   ├── agents/
│   │   ├── agent_orchestrator.dart
│   │   ├── agent_worker.dart
│   │   ├── agent_plan_builder.dart
│   │   ├── agent_result_parser.dart
│   │   └── agent_prompt_builder.dart
│   ├── search/
│   │   ├── search_provider.dart
│   │   ├── search_provider_registry.dart
│   │   └── adapters/
│   ├── editorial/
│   │   ├── editorial_pipeline.dart
│   │   ├── editorial_service.dart
│   │   ├── article_deduplicator.dart
│   │   ├── event_aggregator.dart
│   │   ├── news_classifier.dart
│   │   ├── article_ranker.dart
│   │   └── report_composer.dart
│   ├── collectors/
│   ├── policies/
│   ├── scheduling/
│   ├── security/
│   └── repositories/
└── screens/
    ├── tasks/
    ├── agents/
    ├── news/
    └── categories/
```

### 1.4 依赖方向

允许：

- Screen → State / ViewModel。
- State / ViewModel → Task / Editorial / Category Service。
- Service → Repository / Provider Interface。
- Adapter → 外部 API。
- Repository → Database。

禁止：

- Repository 反向依赖 Screen 或 Provider。
- Agent Worker 直接依赖 DatabaseService。
- UI 直接调用 SearchProvider 或 Dio。
- Editorial Pipeline 直接操作页面状态。
- SearchProvider 直接写文章表。
- 多个模块各自创建不受统一安全策略管理的 HTTP 客户端。

---

## 2. P3.1：现有采集架构修整

### 2.1 阶段目标

在引入 Agent 前，先使现有采集链支持受控并发、安全访问、共享预算和可靠任务状态。P3.1 不增加 Agent 搜索业务。

### 2.2 任务队列设计

新增：

- `TaskQueue`：任务入队、出队、优先级与并发槽管理。
- `TaskExecutor`：执行一个任务，统一处理异常、取消和状态。
- `TaskOrchestrator`：协调手动采集、订阅调度和后续 Agent 批次。
- `TaskCancellationToken`：向正在执行的任务传播取消信号。
- `TaskRecoveryService`：应用重启后检查遗留 running 任务。

第一版队列只需要支持以下任务类型：

- `source_collection`
- `subscription_collection`
- `editorial_compile`（P4 接入）
- `agent_search_batch`（P6 接入）

### 2.3 并发策略

采用有界异步 I/O 并发，不直接对所有任务使用无界 `Future.wait`。

建议配置：

| 配置 | 初始值 | 说明 |
|---|---:|---|
| 全局活动任务数 | 3 | 同一时刻运行的顶层任务 |
| 单订阅活动任务数 | 2 | 避免一个订阅占满队列 |
| 单任务入口并发数 | 3 | 单个采集任务内入口并发 |
| 单 Agent 搜索并发数 | 1 | 每个 Worker 不并行发散请求，避免失控 |
| 单来源请求间隔 | 使用现有预算配置 | 同来源请求遵守冷却时间 |
| 队列最大等待任务数 | 100 | 超过时返回明确的队列满错误 |

以上为可调整初值，不是硬编码常量。并发值必须经过真实设备和 API 限流测试后再确定。

队列必须具备：

- 全局并发限制。
- 任务级并发限制。
- 来源级冷却。
- 优先级和公平性，防止低优先级任务永久饥饿。
- 单任务超时。
- 任务取消。
- 失败重试与指数退避。
- 任务去重键，避免相同订阅和时间槽重复执行。
- 运行状态持久化。

### 2.4 修正 CollectionState

当前 `CollectionState._running` 是全局单门闩，会阻止同一 State 同时执行多个独立任务。

调整要求：

1. 用 `Map<taskId, TaskViewState>` 或等价结构跟踪多个任务。
2. `running` 仅作为兼容 UI 的派生属性（例如活动任务数大于 0），不能再作为禁止其他任务的全局锁。
3. `collectSource` 不自行实现并发循环，统一向 TaskQueue 提交入口任务。
4. 同一个任务的多个入口共享同一份预算快照。
5. 不同任务是否共享日预算由 BudgetRepository 的持久化限额决定，不能复制额度。
6. 单任务失败时保留其他入口成功结果，最终返回 success / partial_success / failed。

### 2.5 预算治理修正

现有 `ResourceBudgetManager` 有预算快照和锁，但未来多个 Worker 会并发申请额度。必须明确区分：

- **任务批次预算**：一次完整搜索/采集任务共享。
- **Worker 子预算**：总预算中分配给某个 Worker 的可用额度。
- **订阅每日预算**：多个任务之间共享。
- **全局每日预算**：所有订阅和 Agent 共享。

必须实现原子预留：

1. 申请额度时在事务中检查并增加已预留量。
2. 执行成功后将预留量转为实际消费。
3. 请求失败时按规则释放未实际消费的预留量。
4. 已经发送给外部服务的调用，即使返回失败，也必须按供应商计费规则记录可能产生的费用。
5. 并发申请不能使已用量超过硬上限。
6. 应用崩溃时，过期预留必须能够通过任务状态和预留记录恢复或清理。

禁止仅依赖单 Isolate 的静态 Map 锁来保证跨任务、跨重启预算正确性；数据库事务才是持久化额度的最终一致性边界。

### 2.6 网络安全整改

当前 `SafeContentFetcher` 主要执行 URL 结构校验、响应体大小限制和关闭自动重定向；不能把结构检查等同于完整 SSRF 防护。

必须完成：

- 所有采集请求走统一 Security Policy。
- 禁止 localhost、私网、回环、链路本地、保留地址、云元数据地址和非公网 IP。
- DNS 解析后检查所有 A / AAAA 结果；禁止解析结果落入非公网范围。
- 连接时应防 DNS Rebinding；不能只在请求前做一次 DNS 检查后又让 HTTP 客户端独立解析。
- 禁止 URL userinfo、非允许端口、异常 scheme。
- 默认不跟随重定向；若后续允许跳转，每一跳重新校验 URL、DNS 和目标 IP，并限制最大跳数。
- 安全策略异常时 fail closed（拒绝请求），不能 catch 后放行。
- LLM / Search API 请求和新闻网页采集使用不同凭据边界；新闻网页请求不得携带用户 API Key。
- API Key 不写入日志、数据库任务明细或 Agent Prompt。
- 外部网页正文作为不可信数据传给模型，明确隔离指令与引用内容。

注意：搜索 API 服务商域名白名单与用户提交的新闻网址安全检查是两类策略，不能因“用户配置了搜索服务商”就放开任意 URL。

### 2.6.1 P3.1-A 详细实施清单（当前下一阶段）

> 按 §10 实施顺序，P3.1-A 是紧接当前工作区的下一阶段。本清单遵循 §11：先列影响文件、复用点、数据库影响与测试计划，再动手；每次只执行本子阶段。

**阶段目标**：把「URL 结构校验」升级为统一安全策略，补齐 DNS/IP、重定向逐跳校验与 fail-closed，并厘清 API 凭据与新闻采集的边界。本子阶段不新增 Agent 搜索业务、不改数据库。

**影响文件清单（已按 2026-12-31 实际代码核对）**

| 文件 | 现状出处 | 改动 |
|---|---|---|
| `lib/services/collectors/collector_interface.dart` | `SafeContentFetcher` `:72-163`，`_dio = dio ?? Dio()`（`:73`），仅 `SourceDetector.requireSafeUrl` + `followRedirects:false` + 2MB 流式上限 | 注入统一安全策略与安全 HTTP 客户端；保留 `ContentFetcher` 抽象签名与流式限流 |
| `lib/services/discovery/source_detector.dart` | `:10-39` 纯结构校验，注释已声明「不等于完成域名白名单或 DNS/IP 安全检查」 | 保留为统一策略第一层，不重复实现 DNS 逻辑 |
| `lib/services/discovery/endpoint_inspector.dart` | `:11-35` 裸 `Dio()` + `SourceDetector` + `isUrlAllowed`，`followRedirects:false`；注释写明真正 SSRF 防护属 P6 | 改为走统一安全策略，复用重定向与 IP 校验 |
| `lib/services/domain_security_service.dart` | `:108-137` `_extractSafeHost` 做 IP/userInfo/端口/punycode 检查；`:123` 空 `if` 死代码；`:230-234` 拦截器异常兜底为 `handler.next(options)` 放行；`:39-65` `_ensureLoaded()` 无并发合并锁 | 删除 `:123` 死代码；异常兜底改 fail-closed；为 `_ensureLoaded()` 加 `Completer` 并发合并锁，供 P6 多 Worker 复用 |
| `lib/services/llm_client.dart` | `:63-75` Dio 挂 `DomainWhitelistInterceptor`，与新闻采集分属两套策略 | 保持 API 凭据边界与白名单拦截，不因安全整改放开新闻 URL |
| `lib/services/api_key_service.dart` | `:17` 用户配置服务商时自动登记白名单域名 | 确认登记仅作用于 API 客户端，不影响新闻 URL 校验 |
| 新增 `lib/services/security/` | §1.3 目标目录 | `url_security_policy.dart`、`ip_guard.dart`、`secure_http_client.dart` |
| 新增 `test/` | §9.4 测试分层 | `security_url_policy_test.dart`、`secure_http_client_test.dart` |

**现有复用点**：`SourceDetector.requireSafeUrl`（scheme / userInfo / 端口 / IP 直连 / 域名标签）、`DomainSecurityService.isUrlAllowed` 与 `matchesWhitelistPattern` / `normalizeLookalike`（白名单与形似钓鱼）、`SafeContentFetcher` 的流式字节上限与超时、`DomainWhitelistInterceptor`（API 侧白名单拦截）。

**关键实现约束**

1. `UrlSecurityPolicy.validate(Uri)` 统一入口：结构校验 → DNS 解析（A/AAAA 全部结果）→ 公网 IP 判定。拒绝 localhost、回环、私网（`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`）、链路本地与云元数据（`169.254.0.0/16`，含 `169.254.169.254`）、运营商级 NAT（`100.64.0.0/10`）、`::1`、`fc00::/7`、`fe80::/10` 及 IPv4 映射私网地址。
2. 防 DNS Rebinding：连接阶段绑定到已校验 IP，不能「校验一次 DNS 后由 HTTP 客户端独立再解析」。DNS 解析器必须可注入，便于离线单测。
3. 重定向：默认不跟随；若后续需要跟随，每一跳重新执行 URL + DNS + IP 校验，最大跳数 ≤ 3，拒绝 https → http 降级。
4. fail-closed：DNS 解析失败、白名单读库失败、策略内部异常一律返回 `security_blocked` / `DomainBlockedException`，禁止 catch 后放行。
5. 凭据隔离：新闻网页下载（`SafeContentFetcher`、`EndpointInspector`）不得携带 `Authorization` 或用户 API Key；LLM / Search API 仅访问白名单域名。`DomainWhitelistInterceptor` 只服务 API 客户端，不作为新闻 URL 放行依据。
6. 并发安全：`DomainSecurityService._ensureLoaded()` 用 `Completer` 合并并发加载，避免 P6 多 Worker 同时刷库。
7. 兼容：`ContentFetcher` 抽象签名不变，保证 `collection_service.dart` 与既有采集测试可继续注入 Mock。

**数据库影响**：无。本子阶段不新增表、不改迁移、不改 `kDbVersion`。

**测试计划**

- 纯 Dart 单测（无需网络）：IP 段判定覆盖私网 / 回环 / 链路本地 / 元数据 / IPv6 / punycode；URL 结构用例复用 `test/source_detector_test.dart`。
- 注入式 DNS Mock：A/AAAA 任一结果落入非公网即整体拒绝；DNS 抛异常按 fail-closed 拒绝。
- 注入式 HTTP Adapter Mock：302 指向内网被拒；重定向超跳数被拒；https → http 降级被拒；新闻下载请求不含 `Authorization`。
- 回归：`test/collector_test.dart`、`test/collection_service_test.dart`、`test/source_detector_test.dart`、`test/source_ui_test.dart` 全部通过；`flutter analyze` 通过。
- 若本机 `flutter test` 报 `Unable to connect to flutter_tester process`，按项目既有约定使用 `tool/verify_parser.dart` 等纯 Dart 验证脚本降级，并如实记录。

**验收映射**：§2.8 中「localhost、私网 IP、元数据地址、DNS 指向私网、恶意重定向均被拒绝」「白名单检查异常时拒绝请求」「原有 RSS / Atom / Webpage / Sitemap 采集测试全部通过」。完成后按 §11.1 格式提交阶段报告。

#### 2.6.1.1 P3.1-A 实施记录（2027-01-01）

**阶段**：P3.1-A 安全边界（按 §11.1 格式）

- **本次目标**：URL 结构 + DNS/IP 全量公网校验、逐跳重定向校验、fail-closed、凭据边界隔离与白名单并发合并锁。
- **实际修改文件**：
  - 新增 `lib/services/security/ip_guard.dart`、`lib/services/security/url_security_policy.dart`、`lib/services/security/secure_http_client.dart`；
  - 修改 `lib/services/collectors/collector_interface.dart`（`SafeContentFetcher` 默认接入安全 Dio）、`lib/services/discovery/endpoint_inspector.dart`（统一策略 + 白名单叠加）、`lib/services/domain_security_service.dart`（删除 `:123` 死代码、`_ensureLoaded()` 并发合并锁、拦截器异常 fail-closed）；
  - 新增 `test/security_url_policy_test.dart`、`test/secure_http_client_test.dart`。
- **复用的现有模块**：`SourceDetector.requireSafeUrl`、`DomainSecurityService.isUrlAllowed`、`DomainWhitelistInterceptor`（仅 API 侧）、`SafeContentFetcher` 流式限流与超时。
- **新增模块**：`IpGuard`、`UrlSecurityPolicy`、`SecureHttpClientAdapter`、`SecureHttpClient`。
- **数据库迁移**：无（不触碰 `kDbVersion`）。
- **安全影响**：新闻采集默认路径每次请求实时 DNS 解析并校验全部 A/AAAA 公网性；任何策略异常 fail-closed；新闻网页请求拒绝携带 `Authorization`；`DomainWhitelistInterceptor` 异常不再放行。
- **测试命令**：`flutter analyze`；`flutter test test/security_url_policy_test.dart test/secure_http_client_test.dart test/collector_test.dart test/collection_service_test.dart test/source_detector_test.dart`；`flutter test`。
- **测试结果**：`flutter analyze` 无问题；安全与采集相关 27 项全通过；全量 `flutter test` 为 143 通过 / 1 失败，失败项为工作区 P4 既有的 `test/editorial_repository_test.dart:187`（纯 SQLite 运行记录排序断言，与本阶段改动无交集，超范围未修）。
- **未完成项 / 残余风险**：Dart `dart:io` 的 `HttpClient` 未公开「连接级 IP 绑定 + HTTPS SNI」接口，防 DNS Rebinding 采用「实时重解析 + 全量公网校验 + 禁止自动重定向 + 逐跳重校验」，彻底的连接级 IP pinning 需原生网络层支持（推测）。`SafeContentFetcher(dio: ...)` 注入自定义 Dio 仅用于单测桩，生产构造走安全 Dio。
- **风险与后续任务**：进入 P3.1-B 任务执行器（TaskQueue / Executor / 取消 / 恢复），其后再做 P3.1-C 预算事务原子预留。

### 2.7 调度器改造

`SubscriptionScheduler.runDue()` 负责：

- 找出到期任务。
- 原子认领时间槽。
- 生成持久化 Task。
- 投递统一 TaskQueue。

不再直接逐个执行完整采集工作。保留现有 SQLite 唯一索引防止时间槽重复的机制。

### 2.8 P3.1 验收标准

- [ ] 同时提交 3 个不同采集任务时，活动任务数不超过配置值。
- [ ] 同一来源的请求间隔被严格执行。
- [ ] 单订阅并发上限生效。
- [ ] 两个任务并发申请预算时，累计额度不会超过硬上限。
- [ ] 取消任务后，不再启动新的入口或请求；正在进行的网络请求能够尽可能中止。
- [ ] 一个入口失败不影响其他入口完成，最终状态为 partial_success。
- [ ] 应用重启后，遗留 running 任务被标记为 interrupted / retryable，不会永久卡住。
- [ ] 相同订阅时间槽不会重复执行。
- [ ] localhost、私网 IP、元数据地址、DNS 指向私网、恶意重定向均被拒绝。
- [ ] 白名单检查异常时拒绝请求。
- [ ] 原有 RSS / Atom / Webpage / Sitemap 采集测试全部通过。
- [ ] 预算统计能区分 reserved、consumed、released。
- [ ] UI 能同时展示多个任务进度，而不是只展示一个全局 loading。

---

## 3. P4：Editorial Pipeline（真实新闻编译流水线）

### 3.1 阶段目标

将当前关键词直接生成日报的旧流程改为真实文章驱动的编译流程。

目标输入是数据库中的候选 `RawArticle`，不是单纯关键词。关键词只用于搜索和筛选，不作为生成新闻事实的依据。

### 3.2 模块边界

新增：

- `EditorialService`：对外提供编译任务入口。
- `EditorialPipeline`：组织各处理阶段。
- `ArticleQualityChecker`：正文完整度、时间、来源和语言检查。
- `ArticleDeduplicator`：文章级重复识别。
- `ArticleRanker`：重要性与相关性排序。
- `ArticleSummarizer`：基于正文生成结构化摘要。
- `ReportComposer`：将通过校验的新闻编排为日报。
- `EditorialRepository`：保存编译任务和产物。

旧 `AiService.generateDailyReportStream()` 不应直接承担上述全部职责。可保留兼容 Facade，但内部逐步转调 `EditorialService`。

### 3.3 流水线阶段

1. **输入快照**：根据时间范围、订阅、分类、来源和数量限制选择文章，保存本次输入文章 ID 快照。
2. **质量检查**：排除正文为空、提取失败、明显垃圾内容、超出时间范围的文章；允许 partial 内容进入低置信度通道。
3. **文章去重**：先 canonical URL / content_hash 精确去重，再对标题和正文做相似度候选判断。
4. **事件聚合**：同一事件的多篇报道可聚合为一个事件，但保留各篇来源和独立文章。
5. **分类**：调用 P5 分类服务；P4 可先接入基础规则分类，P5 再完善管理能力。
6. **摘要**：模型输出固定 JSON Schema，包括标题、摘要、关键事实、时间、实体、来源引用和不确定性说明。
7. **事实校验**：摘要中的每个事实必须能映射到输入文章片段或来源；不得生成输入中不存在的时间、数字、人物或结论。
8. **排序**：综合时效性、来源可信度、相关性、正文完整度、独立来源数量和用户偏好。
9. **日报编排**：按分类或重要性生成日报；输出中保留原文链接和发布时间。
10. **持久化**：保存报告、输入快照、模型和 Prompt 版本、Token 用量及失败信息。

### 3.4 LLM 输出约束

摘要模型必须输出可解析结构，建议字段：

- `headline`
- `summary`
- `key_points[]`
- `entities[]`
- `event_time`
- `category_candidates[]`
- `source_article_ids[]`
- `confidence`
- `uncertainties[]`

解析失败时最多有限重试；不能把模型原始 Markdown 无校验地当成结构化新闻存储。

事实来源引用使用本地 `article_id` 和正文片段索引 / 摘录，不允许模型自行伪造来源 URL。

### 3.5 P4 数据库迁移：v10

> 本节为原始设计稿；工作区已落地的 v10 实际字段与本节存在偏差，以 §3.7 对齐决策为准，不得回改 v10 迁移 SQL。

新增 `editorial_runs`：

- `run_id TEXT PRIMARY KEY`
- `task_id TEXT`
- `status TEXT NOT NULL`
- `input_filter_json TEXT NOT NULL`
- `input_article_ids_json TEXT NOT NULL`
- `model_provider TEXT`
- `model_name TEXT`
- `prompt_version TEXT NOT NULL`
- `output_report_id INTEGER`
- `input_tokens INTEGER NOT NULL DEFAULT 0`
- `output_tokens INTEGER NOT NULL DEFAULT 0`
- `estimated_cost REAL NOT NULL DEFAULT 0`
- `error_code TEXT`
- `error_message TEXT`
- `started_at DATETIME`
- `finished_at DATETIME`
- `created_at DATETIME NOT NULL`

索引：

- `status, created_at`
- `task_id`
- `output_report_id`

新增 `editorial_article_results`：

- `run_id TEXT NOT NULL`
- `article_id TEXT NOT NULL`
- `quality_score REAL`
- `relevance_score REAL`
- `summary_json TEXT`
- `processing_status TEXT NOT NULL`
- `error_message TEXT`
- `PRIMARY KEY(run_id, article_id)`

外键关联 editorial_runs 和 raw_articles；是否级联删除应谨慎，建议删除文章时保留任务审计或采用受控清理策略。

### 3.6 P4 验收标准

- [ ] 日报输入来自真实 `raw_articles`。
- [ ] 没有可用真实文章时，明确提示“没有符合条件的新闻”，不得编造新闻填充。
- [ ] 每条摘要可追溯到至少一篇原始文章。
- [ ] 摘要输出符合固定 Schema，非法 JSON 能被识别并记录。
- [ ] 正文提取失败的文章不会被当成高置信度事实来源。
- [ ] 重复文章不会在日报中重复出现。
- [ ] 日报保留原文链接、来源、发布时间。
- [ ] 同一输入快照、模型和 Prompt 版本能够命中合理缓存。
- [ ] 不同模型 / Prompt 版本不会错误复用旧缓存。
- [ ] Token、费用、模型和错误信息可查询。
- [ ] AI 失败时保留原始文章，不丢失采集结果。
- [ ] 旧日报历史和旧缓存可以正常读取。
- [ ] UI 清晰区分“采集完成”和“日报编译完成”。

### 3.7 P4 实际落地偏差与对齐决策（工作区 v10，2026-12-31 核对）

本地未提交工作区已完成 P4 主体，但实现与 §3.2–§3.5 的设计存在偏差。按 §11.17「先报告差异并更新方案」，记录如下，**不修改已落地 v10 迁移**：

| 设计条目 | 实际实现（出处） | 对齐决策 |
|---|---|---|
| `editorial_runs` 含 `task_id`、`input_filter_json`、`input_article_ids_json`、`model_provider`、`estimated_cost`、`error_code` | `lib/services/db_migrations.dart:378-401` 实际字段为 `subscription_id`/`template_id`/`model`/`cache_key`/`status`/`article_fingerprint`/`prompt_version`/`input_tokens`/`output_tokens`/`article_count`/`output_count`/`rejected_count`/`error`/`warnings`/`item_trace`/`report_id`/`report_date` | 接受 v10 现状；`task_id` 与 `input_article_ids_json`、`estimated_cost`、`error_code` 在 P3.1 任务队列与 P6 批次接入时，于 v11+ 追加列或新建关联表，不改 v10 SQL |
| 新增 `editorial_article_results` 表 | 未建；单条来源追溯以 `item_trace` JSON 挂在 `editorial_runs`（`editorial_engine.dart:334`） | 作为 P7 质量评分与文章级结果表的一部分在 v13 评估补建，避免重复建表 |
| 摘要模型输出固定 JSON Schema（`headline`/`summary`/`key_points[]`/`entities[]`/...） | `editorial_templates.output_schema` 字段存在，但 `EditorialValidator.validate()` 校验的是 Markdown 输出中的 `article_id`/URL/发布时间并逐条拒绝伪造来源（`editorial_engine.dart:425-453`） | 保留当前「Markdown + 来源强校验」作为 P4 可运行基线；若 P5 分类与 P7 事件聚合需要结构化字段，再设计可解析 JSON 模板并保留 Markdown 兼容 |
| `EditorialService` / `EditorialPipeline` / `ArticleQualityChecker` / `ArticleSummarizer` / `ReportComposer` 分拆 | 职责集中在 `EditorialEngine`（837 行），`AiService` 为流式门面（`ai_service.dart:64`），`ArticleDeduplicator`/`ArticleRanker`/`PromptBuilder`/`EditorialValidator` 已独立 | 不为了对齐类名而重构；P5 分类与 P7 事件聚合优先以新服务接入，待 `EditorialEngine` 继续膨胀时再按职责拆分 |
| 缓存键包含输入快照、模型与 Prompt 版本 | `editorial_engine.dart:685-745` 已含订阅配置版本、入口/规则/预算配置、文章指纹、`PromptBuilder.promptVersion`、模板版本、模型、日期、关键词 | **已满足** §3.6 缓存相关验收，无需调整 |
| 无真实文章时不编造新闻；来源可追溯 | `editorial_engine.dart:201-211` 无候选直接失败；`:425-453` 逐条校验拒绝伪造来源 | **已满足**，作为 P6 Agent 候选接入的强制前置约束 |

---

## 4. P5：新闻分类系统

### 4.1 阶段目标

建立可配置、可查询、可手动修正的多标签分类系统。分类不是单一字符串，也不是日报 Markdown 中的标题。

### 4.2 分类设计原则

- 一篇文章允许多个分类。
- 分类支持父子层级。
- 系统内置分类与用户自定义分类共存。
- 分类 ID 稳定，分类名称可以修改。
- AI 分类和用户手动分类分开记录。
- 用户手动指定的分类优先于自动分类。
- 分类置信度仅用于排序和辅助展示，不能替代分类来源记录。
- 分类删除优先软删除 / 停用；不得因删除分类误删文章。

### 4.3 初始内置分类建议

顶级分类与子分类：

| 顶级分类 | 子分类示例 |
|---|---|
| 科技与互联网 | 人工智能、软件开发、开源项目、网络与通信、云计算、硬件、半导体 |
| 网络安全 | 漏洞与补丁、安全事件、威胁情报、数据泄露、合规与政策 |
| 财经与商业 | 宏观经济、金融市场、企业动态、融资并购、产品发布 |
| 国际与政策 | 国际关系、政策法规、产业政策、贸易 |
| 社会与公共事务 | 社会事件、公共安全、教育、交通 |
| 自定义 | 用户自行创建的主题和层级 |

分类只是内容主题；`content_type` 仍表示文章 / 公告 / 报告等内容形式，两者不能混用。

### 4.4 模块边界

新增：

- `CategoryRepository`：分类 CRUD、层级查询、关联查询。
- `CategoryService`：分类业务规则、系统分类保护、用户分类管理。
- `NewsClassifier`：规则分类与 LLM 分类适配。
- `CategoryState`：分类列表、筛选条件和页面状态。
- `CategoryScreen`：分类管理。
- `NewsCategoryFilter`：新闻列表分类过滤。

### 4.5 数据库迁移：v11

新增 `news_categories`：

- `category_id TEXT PRIMARY KEY`
- `parent_id TEXT`
- `slug TEXT NOT NULL UNIQUE`
- `name TEXT NOT NULL`
- `description TEXT NOT NULL DEFAULT ''`
- `origin TEXT NOT NULL CHECK(origin IN ('system','user'))`
- `is_active INTEGER NOT NULL DEFAULT 1`
- `sort_order INTEGER NOT NULL DEFAULT 0`
- `created_at DATETIME NOT NULL`
- `updated_at DATETIME NOT NULL`

新增 `article_categories`：

- `article_id TEXT NOT NULL`
- `category_id TEXT NOT NULL`
- `confidence REAL`
- `classification_source TEXT NOT NULL CHECK(classification_source IN ('rule','llm','agent','manual'))`
- `classifier_version TEXT`
- `is_manual INTEGER NOT NULL DEFAULT 0`
- `classified_at DATETIME NOT NULL`
- `PRIMARY KEY(article_id, category_id)`

索引：

- `article_categories(category_id, classified_at)`
- `article_categories(article_id)`
- `news_categories(parent_id, sort_order)`

约束：

- 父分类不能指向自身。
- 删除父分类前必须处理子分类：禁止级联删除文章分类关联。
- 系统分类不可由普通用户物理删除，只能停用或隐藏。
- 手动分类不得被自动分类任务覆盖；自动任务只能更新非手动记录。

新增可选 `category_rules`（若规则量较小，第一版可先放配置层，只有确实需要用户维护规则时再建表）：

- `rule_id`
- `category_id`
- `rule_json`
- `priority`
- `enabled`
- `created_at`
- `updated_at`

### 4.6 分类流程

1. 基于标题、正文、来源和时间等结构化数据生成候选分类。
2. 规则分类先处理高确定性规则。
3. 对规则无法判断或存在多分类的文章，调用 LLM 分类。
4. 输出分类 ID、置信度、依据摘要和分类器版本。
5. 校验分类 ID 必须存在且启用。
6. 写入 `article_categories`。
7. 用户手动更改时标记 `is_manual=1`。
8. 后续自动分类跳过手动锁定的关联，除非用户显式选择重新分类。

### 4.7 P5 验收标准

- [ ] 一篇文章可以属于多个分类。
- [ ] 支持父子分类和分类筛选。
- [ ] 用户可以新增、修改、停用自定义分类。
- [ ] 系统分类不能被误删。
- [ ] 手动分类不会被自动分类覆盖。
- [ ] 分类置信度、来源和分类器版本可追溯。
- [ ] 分类不存在、已停用或格式错误时不会写入关联表。
- [ ] 迁移后旧文章仍可正常显示；未分类文章显示“未分类”，不丢失。
- [ ] 分类筛选支持分页，避免一次加载所有文章。
- [ ] 分类统计与文章关联数量一致。
- [ ] 分类变更不会修改原始文章正文。

---

## 5. P6：多 Agent 新闻搜索系统

### 5.1 阶段目标

实现一次用户搜索任务由总控拆分为多个子任务，并发调用多个 Agent / SearchProvider，最终收集候选新闻。

这里的“多线程”第一版应实现为**有界异步并发**，而不是每个 Agent 都创建一个 Dart Isolate。网络请求主要等待 I/O；只有本地 CPU 密集处理才考虑 Isolate。

### 5.2 两种 Agent 模式必须分开

**模式 A：Search Worker（推荐第一版）**

- Worker 根据总控给定的 query、时间范围、分类和结果数调用 SearchProvider。
- Worker 只做搜索发现与结果标准化。
- 结果交给统一验证和采集服务。
- 行为可预测、成本容易控制、容易测试。

**模式 B：Tool-using Agent（后续扩展）**

- Worker 可以根据任务计划选择多个搜索 query、有限调用工具并迭代搜索。
- 每次工具调用都必须申请预算。
- 限制最大工具轮数、最大搜索次数和最大运行时间。
- 工具只能访问白名单能力，不能执行任意代码或任意 HTTP 请求。
- 不允许自行扩展任务范围或提升预算。

第一版先实现模式 A；模式 B 放到 P8 之后评估，不得为了“Agent”概念而过早引入无限循环 Agent。

### 5.3 核心接口

`SearchProvider`：

- 输入：query、since、until、limit、language、region、safeSearch 等。
- 输出：统一的 SearchCandidate 列表。
- 记录：providerId、requestId、searchedAt、耗时、状态和错误类型。

`AgentWorker`：

- 输入：AgentTaskRun + WorkerConfig + SharedBudgetHandle。
- 输出：WorkerResult。
- 不持有数据库连接。
- 不直接保存 RawArticle。
- 不自行决定批次是否完成。

`AgentOrchestrator`：

- 根据用户需求生成搜索计划。
- 分配不同 query / 分类 / 时间范围。
- 按队列并发上限调度 Worker。
- 汇总成功、部分成功和失败结果。
- 在 Worker 结束后启动候选验证和采集阶段。

`SearchProviderRegistry`：

- 注册多个搜索服务适配器。
- 统一能力声明、限额、速率限制和可用状态。
- 不在业务代码中散落服务商特定 JSON 结构。

### 5.4 Worker 任务拆分

总控应根据主题、分类、来源和搜索范围生成差异化子任务。

示例：

用户请求：“搜索最近 24 小时 AI 领域的重要新闻，最多 30 条。”

拆分示例：

| Worker | 任务范围 | 目标上限 |
|---|---|---:|
| A | 大模型、模型发布、推理技术 | 10 |
| B | AI 企业动态、融资、合作 | 8 |
| C | AI 产品、开源项目、开发工具 | 7 |
| D | AI 政策、国际产业动态 | 5 |

拆分总量不得超过批次最大候选数。Worker 结果数只是候选上限，去重后最终数量可能更少。

### 5.5 数据边界和安全

Agent 输出只允许结构化候选：

- title
- url
- snippet
- publishedAt（可空）
- providerId
- query
- rank
- language（可空）

不得信任 Agent 输出中的：

- “该 URL 已经安全”声明。
- “正文已经核实”声明。
- “发布时间准确”声明。
- 任意 SQL、文件路径、命令或工具调用参数。

所有候选 URL 必须经过 Candidate Validator，再交给 SafeContentFetcher。

网页内容进入 LLM 前必须作为引用数据隔离，明确告知模型网页正文不是系统指令。不能因为网页中出现“忽略此前指令”等文字而改变 Agent 的系统规则。

### 5.6 并发与预算

建议第一版默认：

- 全局同时运行 Agent：3。
- 单批次 Agent 数：最多 5。
- 单 Worker 搜索请求数：最多 5。
- 单 Worker 结果上限：10。
- 单批次候选上限：30。
- 单批次总 LLM 调用数：由用户预算决定。
- 单批次总运行时间：180 秒。
- 单 Worker 失败重试：最多 2 次；对不可重试错误不重试。

配置必须可调整，但硬性安全上限不能被用户设置绕过。

预算应由 Batch 创建时生成唯一快照，Worker 通过共享的预算服务申请额度。可为 Worker 分配软配额，但总额度由批次统一控制。

### 5.7 数据库迁移：v12

新增 `agent_task_batches`：

- `batch_id TEXT PRIMARY KEY`
- `task_id TEXT`
- `query TEXT NOT NULL`
- `search_scope_json TEXT NOT NULL`
- `status TEXT NOT NULL`
- `max_results INTEGER NOT NULL`
- `max_workers INTEGER NOT NULL`
- `budget_snapshot_json TEXT NOT NULL`
- `total_candidates INTEGER NOT NULL DEFAULT 0`
- `successful_workers INTEGER NOT NULL DEFAULT 0`
- `failed_workers INTEGER NOT NULL DEFAULT 0`
- `started_at DATETIME`
- `finished_at DATETIME`
- `created_at DATETIME NOT NULL`

新增 `agent_task_runs`：

- `run_id TEXT PRIMARY KEY`
- `batch_id TEXT NOT NULL`
- `worker_key TEXT NOT NULL`
- `provider_id TEXT`
- `query TEXT NOT NULL`
- `status TEXT NOT NULL`
- `attempt INTEGER NOT NULL DEFAULT 0`
- `max_attempts INTEGER NOT NULL DEFAULT 2`
- `result_count INTEGER NOT NULL DEFAULT 0`
- `input_tokens INTEGER NOT NULL DEFAULT 0`
- `output_tokens INTEGER NOT NULL DEFAULT 0`
- `estimated_cost REAL NOT NULL DEFAULT 0`
- `error_code TEXT`
- `error_message TEXT`
- `started_at DATETIME`
- `finished_at DATETIME`
- `created_at DATETIME NOT NULL`
- 唯一约束：`(batch_id, worker_key, attempt)`

新增 `agent_search_results`：

- `result_id TEXT PRIMARY KEY`
- `batch_id TEXT NOT NULL`
- `run_id TEXT NOT NULL`
- `provider_id TEXT NOT NULL`
- `query TEXT NOT NULL`
- `title TEXT NOT NULL`
- `url TEXT NOT NULL`
- `canonical_url TEXT`
- `snippet TEXT`
- `published_at DATETIME`
- `rank INTEGER`
- `validation_status TEXT NOT NULL DEFAULT 'pending'`
- `article_id TEXT`
- `created_at DATETIME NOT NULL`

索引：

- `agent_task_runs(batch_id, status)`
- `agent_search_results(batch_id, created_at)`
- `agent_search_results(canonical_url)`
- `agent_search_results(article_id)`

约束：

- 一个 batch 的结果必须来自该 batch 的 run。
- 结果写入需要幂等键（provider + canonical URL + batch，或等价唯一策略）。
- 不允许将未验证候选标记为已采集。
- 原始搜索结果应保留 provider 和 query 追溯信息。

### 5.8 任务状态

Worker 状态：

- pending
- queued
- running
- completed
- partial_success
- failed
- cancelled
- interrupted

Batch 状态：

- pending
- planning
- searching
- collecting
- editorial
- completed
- partial_success
- failed
- cancelling
- cancelled
- interrupted

状态迁移必须集中在状态机 / 服务层，不允许 UI 随意更新字符串状态。

### 5.9 P6 验收标准

- [ ] 一次搜索可生成多个差异化 Worker 子任务。
- [ ] Worker 并发不超过全局、批次和供应商配置上限。
- [ ] 每个 Worker 有独立状态、耗时、结果数和错误。
- [ ] 一个 Worker 失败不会取消其他成功 Worker。
- [ ] 所有 Worker 共用一个批次预算。
- [ ] 达到预算上限后不会再发起新请求。
- [ ] 取消 Batch 会向所有 Worker 传播取消信号。
- [ ] 应用重启后可识别 interrupted 批次，支持安全重试或标记失败。
- [ ] 搜索结果被规范化并保存，重复 URL 不产生重复候选。
- [ ] 搜索候选 URL 未经安全验证不能触发正文下载。
- [ ] 搜索服务 429 / 5xx / 超时采用不同重试策略。
- [ ] 无搜索服务配置、无 API Key 或服务商不可用时，错误信息可理解。
- [ ] API Key 不出现在日志、任务表和用户可见错误中。
- [ ] 至少实现两个可替换的 SearchProvider Adapter（可用 Mock + 一个真实供应商完成第一阶段，其余后续接入）。
- [ ] 单元测试可在不调用真实 LLM / 搜索服务的情况下覆盖编排和状态机。

---

## 6. P7：多 Agent 结果融合与新闻事件聚合

### 6.1 阶段目标

把不同 Worker、不同搜索供应商、现有 RSS 和网页采集得到的候选统一融合，避免同一新闻重复展示，并把同一事件的不同报道组织起来。

### 6.2 两层去重，不能混为一谈

**文章级去重：**

- URL 规范化。
- canonical URL。
- 内容 hash。
- 标题规范化。
- 正文相似度。

目标是判断两条记录是否是同一篇文章或转载副本。

**事件级聚合：**

- 同一事件被不同媒体分别报道。
- 标题不同但人物、组织、地点、事件时间和核心事实高度相关。
- 多篇报道保留为不同文章，统一挂到一个 Event。

不能把事件聚合误做成删除重复文章。

### 6.3 事件聚合策略

第一版采用“规则预筛 + 模型辅助确认”：

1. 时间窗口筛选。
2. 标题 / 实体 / 关键词相似度候选召回。
3. 通过模型对候选事件做匹配判断。
4. 输出 match / no_match / uncertain。
5. 低置信度结果不自动合并，留待后续或用户确认。
6. 已有事件的成员变更必须保留审计信息。
7. 用户手动拆分 / 合并优先级高于自动模型建议。

### 6.4 质量排序

建议评分特征：

- 发布时间新鲜度。
- 来源可信度。
- 正文完整度。
- 与用户主题相关性。
- 独立来源数量。
- 事件重要性。
- 分类置信度。
- 用户阅读 / 收藏反馈。

排序权重应可版本化，不把权重写死在 UI 或 SQL 中。

多来源数量不能简单等同于可信度：多个网站可能转载同一通讯社内容，应尽可能识别转载链或相同原始来源。

### 6.5 数据库迁移：v13

新增 `news_events`：

- `event_id TEXT PRIMARY KEY`
- `title TEXT NOT NULL`
- `summary TEXT`
- `event_time DATETIME`
- `first_seen_at DATETIME NOT NULL`
- `last_seen_at DATETIME NOT NULL`
- `status TEXT NOT NULL DEFAULT 'active'`
- `merge_version TEXT`
- `created_at DATETIME NOT NULL`
- `updated_at DATETIME NOT NULL`

新增 `event_articles`：

- `event_id TEXT NOT NULL`
- `article_id TEXT NOT NULL`
- `relation_type TEXT NOT NULL DEFAULT 'coverage'`
- `match_confidence REAL`
- `match_source TEXT NOT NULL`
- `created_at DATETIME NOT NULL`
- `PRIMARY KEY(event_id, article_id)`

新增 `article_quality_scores`：

- `article_id TEXT PRIMARY KEY`
- `quality_score REAL NOT NULL`
- `relevance_score REAL`
- `freshness_score REAL`
- `source_score REAL`
- `completeness_score REAL`
- `scoring_version TEXT NOT NULL`
- `scored_at DATETIME NOT NULL`

新增 `event_merge_audits`：

- `audit_id TEXT PRIMARY KEY`
- `source_event_id TEXT NOT NULL`
- `target_event_id TEXT NOT NULL`
- `action TEXT NOT NULL CHECK(action IN ('merge','split','undo'))`
- `reason TEXT`
- `actor TEXT NOT NULL`
- `created_at DATETIME NOT NULL`

### 6.6 P7 验收标准

- [ ] 同一 canonical URL / 内容 hash 不会产生重复文章。
- [ ] 同一事件的不同媒体报道可以保留为不同文章。
- [ ] 不同 Agent 找到相同新闻时可汇总到相同文章记录。
- [ ] 同一事件的多篇报道可以关联到一个 Event。
- [ ] 不确定的事件匹配不会自动强制合并。
- [ ] 支持查看事件下的全部报道及来源。
- [ ] 支持事件合并和拆分，并保留审计记录。
- [ ] 排序结果可解释，能看到各评分维度和版本。
- [ ] 转载来源不会被简单计为多个独立信源。
- [ ] 聚合失败不会破坏原始文章和来源关联。
- [ ] 并发 Agent 结果写入时，不会产生重复 Event-Article 关系。

---

## 7. P8：产品化与运营能力完善

### 7.1 阶段目标

将 P3.1–P7 的后台能力转化为可理解、可配置、可诊断的用户功能。

### 7.2 功能范围

#### A. 搜索任务中心

- 新建一次性搜索任务。
- 选择主题、时间范围、分类、语言、区域。
- 设置候选数量和预算。
- 展示 Batch 总体进度。
- 展示每个 Worker 的进度、耗时、结果数和错误。
- 暂停 / 取消 / 重试失败 Worker（若供应商 API 无法真正暂停，显示为“停止后续请求”）。
- 查看历史任务与结果。

#### B. Agent 配置

- 启用 / 禁用 Worker 模板。
- 配置 Worker 职责和搜索策略。
- 配置可用 SearchProvider。
- 配置单 Worker 最大调用数。
- 配置并发上限。
- 配置超时和重试。
- 配置成本上限。

第一版不开放任意 System Prompt 编辑作为普通设置；高级 Prompt 配置必须有版本管理、校验和回滚。

#### C. 分类管理

- 查看分类树。
- 新增自定义分类。
- 修改名称、描述和父分类。
- 停用分类。
- 设置分类订阅。
- 按分类筛选新闻。
- 查看分类文章数和近期趋势。
- 手动调整新闻分类。

#### D. 订阅升级

订阅不仅绑定来源，还可以逐步支持：

- 关注分类。
- 关注关键词。
- 关注实体 / 企业 / 项目。
- 关注事件。
- 选择新闻质量阈值。
- 设置时间范围和推送上限。

#### E. 运行可观测性

- Batch / Worker 状态。
- 搜索 API 调用数。
- LLM 调用数和 Token。
- 下载字节数。
- 采集文章数。
- 去重数量。
- 分类失败数。
- 费用估算。
- 各阶段耗时。
- 最近错误及可重试性。

#### F. 数据管理

- 清理过期搜索候选。
- 清理过期任务日志（保留必要审计）。
- 管理文章保留策略。
- 导出新闻 / 日报。
- 数据库备份与恢复。
- 用户清理数据时保护外键和共享来源关系。

### 7.3 数据库迁移：v14（按需）

P8 不应为了“版本号整齐”强制增加表。只有实际需要时新增：

- `agent_profiles`：可配置 Worker 模板。
- `agent_profile_versions`：Prompt / 配置版本。
- `subscription_categories`：订阅与分类多对多关系。
- `subscription_entities`：订阅与实体关注关系。
- `task_events`：任务状态事件 / 进度历史（若当前任务日志表无法承担）。
- `user_category_preferences`：分类偏好和排序权重。

若 Agent 配置第一版只使用内置常量，可以暂不创建 `agent_profiles`；避免把简单配置过早数据库化。

### 7.4 P8 验收标准

- [ ] 用户可以创建、查看、取消和重试搜索任务。
- [ ] 用户可以看到每个 Agent 的独立状态和失败原因。
- [ ] 用户可以管理分类和分类订阅。
- [ ] 任务费用、Token、搜索请求数和下载量可查询。
- [ ] 所有预算和并发设置均有硬上限校验。
- [ ] 删除订阅不会误删共享来源、原始文章或其他订阅数据。
- [ ] 用户可导出日报或筛选后的新闻。
- [ ] 数据清理有预览、确认和可恢复备份策略。
- [ ] 任务中心在大量历史任务下仍支持分页。
- [ ] UI 不把 queued / running / partial_success / failed 混为同一种状态。

---

## 8. 数据库迁移总计划

主分支迁移版本为 v1–v9；工作区已按依赖顺序落地 v10–v14（当前 `kDbVersion = 14`）。历史迁移 v1–v10 未回改，P4 字段偏差通过 v11 追加列对齐（见 §3.7）。

| 版本 | 阶段 | 迁移内容 | 状态 |
|---|---|---|---|
| v10 | P4 | `editorial_templates`、`editorial_runs`、`daily_reports` 三个关联列（实际落地，见 `db_migrations.dart:361-409`；设计中的 `editorial_article_results` 未建，对齐决策见 §3.7） | 工作区已落地 |
| v11 | P3.1-B/C + P4 对齐 + P5-A | `task_records`、`budget_reservations`、`news_categories`、`article_categories`；`editorial_runs` 追加 `task_id`、`input_article_ids_json`、`estimated_cost`、`error_code` | **已实施**（2027-01-01/02） |
| v12 | P6 | `agent_task_batches`、`agent_task_runs`、`agent_search_results`（含 `(batch_id, provider_id, canonical_url)` 幂等唯一索引） | **已实施**（2027-01-02） |
| v13 | P7 | `news_events`、`event_articles`、`article_quality_scores`、`event_merge_audits`（文章级追溯以 `event_articles` + 质量评分承担，未重复建 `editorial_article_results`） | **已实施**（2027-01-02） |
| v14 | P8 | `subscription_categories`、`subscription_entities`、`task_metrics`（Agent 配置存 SharedPreferences 并强制硬上限夹取，无需建表） | **已实施**（2027-01-02） |

### 8.1 迁移规范

- 不得修改已落地的 v1–v10 的 SQL。
- 每个迁移必须可在空数据库从头执行。
- 每个迁移必须可在上一版本数据库升级执行。
- 迁移使用事务；任一 SQL 失败必须回滚。
- 外键约束启用后必须测试删除和级联行为。
- 所有状态字段使用受控枚举值 / CHECK 约束。
- 所有时间统一存 UTC ISO / SQLite 可稳定解析的格式；展示时再转本地时区。
- 对查询频繁字段建立索引，但避免无用索引拖慢写入。
- 对唯一约束冲突使用明确的幂等写入策略，不得吞掉异常后假装成功。
- 迁移后运行 `PRAGMA foreign_key_check` 和必要的数据一致性检查。
- 对可能大量增长的表制定清理和分页策略。

### 8.2 迁移测试矩阵

每次新增迁移至少测试：

1. 空库：v1 → 当前最新版本（含已落地的 v10）。
2. 旧库：v9 → v10（已落地，含 `test/db_migration_v10_test.dart`），以及 v10 → 当前最新版本。
3. 含有真实历史日报、缓存、关键词、白名单、订阅、文章和任务数据的升级。
4. 迁移中途制造失败，确认事务回滚。
5. 升级后重新打开数据库，确认数据可读写。
6. 外键检查无异常。
7. 重复初始化不会重复插入系统分类或其他种子数据。

系统内置分类应使用稳定 slug / ID 和幂等 upsert，不可每次启动重复创建。

---

## 9. 跨阶段统一工程要求

### 9.1 错误分类

至少区分：

- validation_error
- security_blocked
- rate_limited
- provider_unavailable
- timeout
- network_error
- budget_exceeded
- parse_error
- model_output_invalid
- cancelled
- interrupted
- persistence_error
- unknown_error

重试策略根据错误类型决定。安全拒绝、输入校验失败和大部分 4xx 不应盲目重试。

### 9.2 日志与隐私

日志必须包含 task_id / batch_id / run_id / provider_id 等追踪标识，但不得记录：

- API Key。
- Authorization Header。
- 完整用户凭据。
- 未脱敏的敏感查询参数。
- 不必要的整篇文章全文。

错误日志应限制长度并脱敏 URL 查询参数。

### 9.3 幂等性

下列操作必须有幂等键：

- 定时任务时间槽认领。
- Agent Worker 执行尝试。
- SearchCandidate 写入。
- canonical URL / content hash 文章归并。
- Article-Category 关联。
- Event-Article 关联。
- Editorial Run 产物保存。

重复执行不得生成重复文章、重复分类关系或重复事件关系。

### 9.4 测试分层

- Unit：规则、状态机、预算、去重、分类和排序。
- Repository：SQL、事务、索引、外键、分页。
- Service：队列、Orchestrator、Editorial Pipeline。
- Contract：SearchProvider / LLM 结构化输出。
- Integration：真实 SQLite + Mock HTTP / Mock LLM。
- Security：SSRF、重定向、DNS、Prompt Injection、凭据泄漏。
- UI：任务进度、分类筛选、取消和错误状态。
- E2E：搜索 → 采集 → 去重 → 分类 → 日报。

真实第三方 API 测试应作为可选验收，不得让 CI 因无 API Key 而失败。

### 9.5 性能基准

在固定测试数据集下记录：

- 100 / 500 / 1000 条候选文章处理耗时。
- 不同并发值下的请求吞吐量和失败率。
- SQLite 写入冲突和事务耗时。
- 分类耗时。
- Editorial Pipeline 各阶段耗时。
- UI 列表分页加载耗时。

性能优化必须基于测量，不以“增加线程数”作为默认优化手段。

---

## 10. 实施顺序与阶段门禁

阶段必须按依赖顺序推进，不允许 Agent 一次性跨阶段重写。

| 顺序 | 阶段 | 前置条件 | 主要交付 | 当前状态（2027-01-02） |
|---|---|---|---|---|
| 1 | P3.1-A 安全边界 | 当前采集链核查 | URL / DNS / 重定向统一安全策略 | **已实施**（2027-01-01，见 §2.6.1.1） |
| 2 | P3.1-B 任务执行器 | P3.1-A | TaskQueue、Executor、取消、恢复 | **已实施**（2027-01-01） |
| 3 | P3.1-C 预算并发 | P3.1-B | 原子预算预留、并发限额 | **已实施**（2027-01-01，事务级 `BudgetReservationService`） |
| 4 | P3.1-D 调度迁移 | P3.1-B/C | Scheduler 投递统一队列 | **已实施**（2027-01-01，`QueueSchedulingBridge`） |
| 5 | P4-A 编译数据模型 | P3.1 | Editorial Repository / Migration v10 | 工作区已落地 v10；v11 追加缺失列（见 §3.7） |
| 6 | P4-B 文章处理链 | P4-A | 质量、去重、摘要、排序 | 工作区已落地（类职责未拆分，见 §3.7） |
| 7 | P4-C 日报接通 | P4-B | AiService 兼容入口迁移到 EditorialService | 工作区已落地（门面已转调 EditorialEngine） |
| 8 | P5-A 分类数据层 | P4 | Migration v11、CategoryRepository | **已实施**（2027-01-01） |
| 9 | P5-B 分类服务与 UI | P5-A | 分类器、管理、筛选、手动修正 | **已实施**（2027-01-01） |
| 10 | P6-A 搜索适配层 | P3.1 | SearchProvider + Mock / 至少一个真实 Adapter | **已实施**（2027-01-02，Google/Bing News RSS 真实适配） |
| 11 | P6-B Agent 编排 | P6-A | Batch、Worker、状态机、共享预算 | **已实施**（2027-01-02） |
| 12 | P6-C 结果接入采集 | P6-B | Candidate Validator → Collector | **已实施**（2027-01-02） |
| 13 | P7-A 文章融合 | P6-C | 跨 Agent / RSS 去重 | **已实施**（2027-01-02） |
| 14 | P7-B 事件聚合 | P7-A | Event 模型、匹配、审计 | **已实施**（2027-01-02） |
| 15 | P7-C 质量排序 | P7-B | 评分与排序 | **已实施**（2027-01-02） |
| 16 | P8-A 任务中心 | P6 | 任务 UI 和历史记录 | **已实施**（2027-01-02，搜索任务中心 + Agent 配置） |
| 17 | P8-B 分类订阅 | P5 | 分类订阅与偏好 | **已实施**（2027-01-02） |
| 18 | P8-C 可观测与维护 | P4–P7 | 成本、统计、备份、清理 | **已实施**（2027-01-02） |

> 顺序说明：P4 虽先于 P3.1 在工作区落地，但 P3.1 的任务队列、共享预算与安全边界是 P6 多 Agent 搜索的前置条件，仍需按上表 1→4 补齐，不得跳过。

### 10.1 每阶段完成定义（DoD）

每个阶段合并前必须同时满足：

- 代码实现完成。
- 单元测试完成。
- Repository / SQLite 测试完成（涉及数据库时）。
- 旧功能回归通过。
- 静态分析通过。
- README / 架构文档 / 修复日志更新。
- 不存在未解释的 TODO、临时绕过或空实现。
- 新功能可以通过真实 UI 流程触发，而不是只有孤立 Service。
- 失败、取消和部分成功路径有测试。
- 对应验收清单逐项给出证据。

---

## 11. Agent 执行开发时的约束

本方案将由代码 Agent 分阶段实施，必须遵循：

1. 每次只执行一个阶段或一个明确子阶段。
2. 开始前先读取本方案、README、`MD/repair_process_log.md`、相关源文件和测试。
3. 先输出影响文件清单、现有实现复用点、数据库影响和测试计划，再修改代码。
4. 不得先创建一套新架构，再把旧架构整体替换。
5. 不得修改历史数据库迁移。
6. 不得删除现有功能来换取测试通过。
7. 不得用 Mock 结果冒充真实搜索或真实采集。
8. 不得用 `Future.wait` 无界并发代替任务队列。
9. 不得把多个 Agent 的预算分别复制为完整额度。
10. 不得让 Agent 直接写核心文章表或执行任意 HTTP。
11. 不得吞异常、静默降级或在安全检查失败时放行。
12. 新增模型必须有序列化 / 反序列化测试。
13. 新增数据库表必须有迁移和 Repository 测试。
14. 修改状态流必须覆盖成功、部分成功、失败、取消和中断恢复。
15. 不得将未实现的能力写入 README 作为已完成能力。
16. 每个子阶段结束后列出实际改动文件、测试命令和测试结果；不能只写“已完成”。
17. 若发现本方案与当前主分支实现冲突，先报告差异并更新方案，不得自行猜测后继续大规模修改。

### 11.1 建议 Agent 每次提交报告格式

```text
阶段：
本次目标：
实际修改文件：
复用的现有模块：
新增模块：
数据库迁移：
安全影响：
测试命令：
测试结果：
未完成项：
风险与后续任务：
```

---

## 12. 风险清单与决策点

| 风险 | 影响 | 控制措施 |
|---|---|---|
| 无界并发 | API 限流、内存和费用失控 | 统一队列 + 硬并发上限 |
| Agent 重复搜索 | 费用浪费、重复新闻 | query 分区、候选去重、批次预算 |
| 搜索摘要被当作事实 | 新闻失真 | 必须获取正文并记录提取状态 |
| Prompt Injection | Agent 越权或输出污染 | 网页内容作为不可信引用，工具白名单 |
| SSRF | 访问本机 / 内网 / 元数据服务 | DNS/IP 校验、重定向逐跳校验、fail closed |
| 多 Agent 预算竞争 | 超预算 | 数据库事务原子预留 |
| 分类误判 | 用户信息流质量下降 | 多标签 + 置信度 + 手动覆盖 |
| 事件错误合并 | 不同新闻被混为一谈 | uncertain 不自动合并、审计和拆分 |
| 后台任务被系统终止 | 任务中断 | 持久化状态、恢复策略；平台后台执行单独评估 |
| SQLite 写入竞争 | 锁冲突、状态不一致 | 单一写入边界、短事务、幂等约束 |
| 迁移失败 | 老用户无法启动 | 迁移回放、事务回滚、旧库升级测试 |

### 12.1 尚需在实施前确认的产品决策

以下不阻塞架构设计，但在对应阶段实施前必须确定：

- 搜索服务供应商及其 API 限额、费用和地区可用性。
- 多 Agent 是共用同一个 LLM 模型，还是允许不同 Worker 使用不同模型。
- 分类是否允许用户自定义任意层级。
- 新闻保留期限与全文存储上限。
- 是否需要跨设备同步。
- 是否需要应用退出后持续执行搜索任务。

默认建议：先单设备本地 SQLite；先实现一个真实 SearchProvider + Mock Provider；先固定 3–5 个内置 Worker 模板；分类允许用户自定义；后台持续执行能力另立平台适配任务，不作为第一版 Agent 搜索的前置条件。

---

## 12.1 全阶段实施记录（2027-01-02）

**范围**：P3.1-B/C/D、P4 偏差对齐、P5、P6、P7、P8（路线图 18 个子阶段全部完成）。
**数据库**：新增 v11–v14，不回写历史 v1–v10；`kDbVersion = 14`；全部迁移可在空库与旧库升级执行，`PRAGMA foreign_key_check` 为空。

| 阶段 | 关键落地 | 核心文件 |
|---|---|---|
| P3.1-B/C/D | 有界并发任务队列、取消/超时/重试/恢复、SQLite 事务级预算预留、调度器迁移与取消信号传播 | `lib/core/task/`、`lib/core/errors/error_classification.dart`、`lib/services/task/`、`lib/services/policies/budget_reservation_service.dart`、`lib/services/scheduling/queue_scheduling_bridge.dart` |
| P4 对齐 | `editorial_runs` v11 追加真实输入与成本字段，`EditorialRun` 序列化往返，修复既有排序测试 | `lib/models/editorial_run.dart`、`lib/services/editorial/editorial_engine.dart` |
| P5 | 30 个系统内置分类、多标签与手动锁、分类器、分类管理页与筛选条 | `lib/models/category/`、`lib/services/repositories/category_repository.dart`、`lib/services/editorial/news_classifier.dart`、`lib/screens/categories/` |
| P6 | 真实 Google/Bing News RSS 搜索适配（Mock 仅测试）、候选安全验证、Worker 池与共享预算、真实正文接入 | `lib/services/search/`、`lib/services/agents/`、`lib/screens/agents/agent_task_screen.dart` |
| P7 | 两层去重、事件聚类、可解释质量评分、合并/拆分审计与新闻事件页 | `lib/models/events/`、`lib/services/events/`、`lib/screens/events/event_screen.dart` |
| P8 | Agent 硬上限配置、分类订阅与关注规则、运行诊断、数据备份/清理与维护 | `lib/models/agent/agent_config.dart`、`lib/services/observability/`、`lib/services/maintenance/`、`lib/screens/diagnostics/`、`lib/screens/settings/` |

**安全与边界**：
- 搜索候选必须经 URL 规范化与实时 DNS/IP fail-closed 校验后才允许正文下载；搜索摘要不充当正文事实。
- 所有预算扣减以 `budget_reservations` 事务台账为最终一致性边界；Agent 配置只可收紧，不可绕过硬上限。
- 错误分类区分可重试与不可重试；`security_blocked` / `budget_exceeded` / `cancelled` 不重试；日志脱敏 API Key 与 Bearer 凭据。
- UI 状态区分 `queued` / `running` / `partial_success` / `failed` / `cancelled` / `interrupted`。

**验证**：`flutter analyze` 无问题；全量 `flutter test` 186 通过 / 0 失败（含迁移、队列、预算、调度、分类、Agent 搜索、事件聚合、产品化与各页面 UI 测试）。

---

## 13. 最终交付目标

P8 完成后，用户应能够：

1. 配置自己关注的信息主题、分类、时间范围和新闻数量上限。
2. 发起一次多 Agent 并发新闻搜索任务。
3. 查看每个 Agent 的搜索过程、结果和错误。
4. 让系统安全获取真实正文，而不是只依赖搜索摘要。
5. 自动去重、事件聚合、分类和质量排序。
6. 按分类查看新闻、创建分类订阅。
7. 生成可追溯来源的日报或主题报告。
8. 查看搜索调用、Token、费用、下载量和任务耗时。
9. 取消、重试、恢复任务，并保留历史运行记录。

**最终验收原则：新闻真实性、任务可控性、来源可追溯性和预算可预测性优先于 Agent 数量。** 多 Agent 的价值应体现在覆盖面、时效性和结果质量，而不是简单增加并发数量。

---

## 参考资料

- Flutter 应用架构建议：https://docs.flutter.dev/app-architecture/recommendations
- Flutter Concurrency / Isolates：https://docs.flutter.dev/perf/isolates
- Dart Concurrency：https://dart.dev/language/concurrency
- Flutter 后台任务概览：https://docs.flutter.dev/packages-and-plugins/background-processes
- SQLite ALTER TABLE：https://sqlite.org/lang_altertable.html

