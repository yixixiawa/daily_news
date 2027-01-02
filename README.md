# 个性化早晨日报 App（Flutter）

基于用户关键词的 AI 个性化新闻日报应用。用户预输入关键词 → AI 检索互联网信息 → 生成每日早报 → 用户反馈（更多/更少/星级评分）→ 动态调整关键词权重 → 持续个性化闭环。

> **支持平台：Android / iOS（移动端）**。项目不打算适配桌面端，`windows/`
> 平台目录已移除；如需临时在桌面预览，可用 `flutter create --platforms=windows .` 重新生成。
>
> 本项目为个人业余练手项目，无商业用途。

## 技术栈

| 层级    | 选型                                  |
| ----- | ----------------------------------- |
| 框架    | Flutter 3.x（Material 3，支持日/夜模式）     |
| 状态管理  | Provider（ChangeNotifier 统一事件流）      |
| 本地存储  | sqflite（SQLite）+ 保留天数可自定义（默认 30 天，可设永久保留） |
| 网络请求  | Dio + 域名白名单拦截器                      |
| AI 集成 | 第三方 OpenAI 兼容 API / MCP 网关（超时重试 + 离线兜底）    |
| 本地通知  | flutter_local_notifications（每日定时推送 + 静默时段） |

## 功能清单

### 🔴 高优先级（核心体验必备）

| 功能             | 说明                                          | 落地文件/组件                                                   |
| -------------- | ------------------------------------------- | ----------------------------------------------------------- |
| **加载状态与骨架屏**   | 日报生成 3-10 秒期间显示 Skeletonizer 骨架卡片，避免白屏      | `home_screen.dart` `_LoadingView`                           |
| **生成失败降级方案**   | AI 调用失败时使用本地缓存的"昨日精选 + 近 3 天热门"生成回顾日报     | `ai_service.dart` `generateOfflineReport()`                 |
| **内容去重机制**     | 按 `## ` 小节标题做 MD5 去重，避免多关键词导致重复内容              | `ai_service.dart` `_dedupeContent()`                        |
| **日报生成进度条**    | 生成过程流式更新：准备 → 检索每个关键词 → 生成 → 解析去重 → 完成       | `ai_service.dart` `generateDailyReportStream()`             |
| **关键词管理页面**    | 独立页面：关键词列表、权重进度条、权重调整、删除、智能推荐采纳          | `keyword_management_screen.dart`                            |
| **推送开关与时段自定义** | 支持设置每日推送时段（起止时间），随时关闭推送                      | `preferences_service.dart` / `settings_screen.dart`         |
| **日报分享功能**     | 一键分享日报文本；导出 Markdown / PDF 后调用系统分享                | `share_export_service.dart` + `report_card.dart`            |

### 🟡 中优先级（增强个性化与粘性）

| 功能          | 说明                                    | 落地文件/组件                                        |
| ----------- | ------------------------------------- | ------------------------------------------------ |
| **日报质量评分**  | 1-5 星评分，入库用于后续评估 Prompt 效果             | `report_ratings` 表 / `_RatingStars`             |
| **关键词自动发现** | 基于历史日报关键词共现频率推荐"你可能也关注"            | `ai_service.dart` `suggestKeywords()`            |
| **日报摘要朗读**  | TTS 朗读日报标题与摘要                            | `tts_service.dart` + `report_card.dart`          |
| **多日报对比**   | 并列展示今日/昨日日报，标注关键词新增/消失/共同         | `report_compare_screen.dart`                     |
| **数据导出**    | 导出 Markdown 文件或 PDF 文件                    | `share_export_service.dart`                      |
| **多设备同步占位** | `daily_reports` 增加 `sync_status` 字段，预留云端同步 | `database_service.dart` v2 迁移                   |
| **静默模式**    | 设置深夜等静默时段，通知自动顺延至静默结束后          | `notification_service.dart` / `settings_screen.dart` |

### 🟢 低优先级（长期迭代亮点）

| 功能         | 说明                                          | 落地文件/组件                                     |
| ---------- | ------------------------------------------- | --------------------------------------------- |
| **日报智能摘要** | 日报摘要置顶展示，作为日报卡片头部                         | `report_card.dart`                            |
| **情绪分析**   | 本地情绪词典分析日报情绪倾向，显示 正面/中性/负面 标签         | `ai_service.dart` `analyzeSentiment()`        |
| **历史日报搜索** | 按关键词搜索历史日报标题/摘要/正文/关键词；SQLite 支持 FTS5 时使用 trigram 全文索引（兼容中文子串），否则自动回退 LIKE | `database_service.dart` `searchReports()`     |
| **周报自动生成** | 聚合最近 7 天日报生成本地周报，可分享/导出                | `weekly_report_screen.dart`                   |
| **AI 对话模式** | 基于当前日报内容向 AI 提问（调用已配置的 LLM）            | `ai_chat_screen.dart`                         |

### 🚀 智能缓存与预加载（本次新增）

| 功能 | 说明 | 落地文件/组件 |
| --- | --- | --- |
| **智能缓存** | 相同输入（日期+关键词+模型）的日报解析结果本地缓存，秒出且省 Token；手动「重新生成」可强制刷新 | `ai_service.dart` 缓存读写 + `database_service.dart` `report_response_cache` 表（v4 迁移） |
| **智能预加载** | 启动后 / WiFi 下自动提前生成今日日报并缓存，打开 App 即看；可配置仅 WiFi、可手动触发 | `app_state.dart` `_maybePreload()` + `preferences_service.dart` |
| **缓存管理** | 设置页展示缓存条数、一键清除 | `settings_screen.dart` + `app_state.clearCache()` |

### 🗄️ 存储与清理（本次新增）

| 功能 | 说明 | 落地文件/组件 |
| --- | --- | --- |
| **保留时长自定义** | 预设 7 / 30 / 90 / 180 / 365 天 + 永久保留，也支持输入任意天数（1~3650）；改完立即按新策略清理 | `settings_screen.dart` `_pickRetentionDays()` + `preferences_service.dart` |
| **立即清理** | 按当前策略立刻清理超期日报，**并同步清理对应日期的生成缓存**，反馈清理条数 | `app_state.purgeExpiredNow()` |
| **存储用量展示** | 展示日报/反馈/缓存条数与数据库估算占用（KB/MB） | `database_service.getStorageStats()` + `models/storage_stats.dart` |
| **收藏豁免** | 收藏的日报在任何保留策略下都不会被清理 | `database_service.purgeExpiredRecords()` |

### 📰 阅读体验升级（本次新增）

| 功能 | 说明 | 落地文件/组件 |
| --- | --- | --- |
| **新闻卡片化** | 把日报 Markdown 正文解析为结构化条目，每条一张卡片（分类 / 标题 / 要点 / 命中关键词），整卡可点 | `services/report_parser.dart` + `widgets/news_item_card.dart` + `models/news_item.dart` |
| **新闻详情路由** | 卡片点击进入详情页：完整正文、来源链接（可复制后浏览器打开）、单条朗读、分享、就这条内容追问 AI | `screens/news_detail_screen.dart` |
| **精简 / 详细切换** | 精简=一句话要点快速扫读；详细=要点卡片 + 完整正文。偏好持久化 | `preferences_service.dart` `ReportDetailLevel` + `home_screen.dart` + 设置页 |
| **通用设置弹窗** | 首页右上角「快速设置」底部弹窗：详略、自动播报、重新生成、预加载、清缓存、白名单、日志 | `widgets/quick_settings_sheet.dart` |
| **语音播报** | 卡片/详情页单条朗读、日报摘要朗读、生成后自动播报；本地合成不联网 | `services/tts_service.dart`（`speaking` 可被 UI 监听） |
| **运行日志查看** | 应用内查看 `app_debug.log`（最近 500 行，最新在上），支持复制/清空，按 `[ERROR] [层]` 定位 | `screens/log_viewer_screen.dart` + `core/log.dart` `readLog/clearLog` |
| **来源归属** | 每条新闻标注「来源 · 域名」，回答"这条内容是从哪个网站检索到的"：优先取条目内链接 → 正文「来源：xxx」标注 → 日报 `sources` 按序对应 | `report_parser.dart` `_resolveSource()` + 卡片/详情页展示 |
| **标题与内容去重** | 标题取短语式小标题（加粗段/首个子句，≤24 字、不带句号），摘要取标题之后的具体内容；两者相同时 UI 只展示标题 | `report_parser.dart` `_extractTitle/_extractSummary` + `NewsItem.hasDistinctSummary` |
| **主题明暗** | 默认跟随系统（ThemeMode.system），也可强制浅色/深色；偏好持久化 | `preferences_service.dart` `AppThemeMode` + `main.dart` `_AppShell` |

### 🧠 域名白名单自动学习（本次新增）

内置规则从 13 条扩充到 **78 条**（政府/监管、央媒、门户、财经、科技、国际媒体、
通用参考），并实现从用户自己的日报中**自动学习**新域名：

| 环节 | 做法 | 落地位置 |
| --- | --- | --- |
| 样本来源 | 每篇日报的 `sources` 与正文链接，即"AI 实际引用过的域名" | `WhitelistLearningService.learnFromReport()` |
| 一票否决 | IP 直连、punycode、高风险顶级域（.tk/.ml/.xyz…）、与白名单域名形似（homoglyph）→ 直接标记 rejected，不再重复打扰 | `evaluate()` |
| 加权打分 | 引用 ≥3 次 +3、可信 TLD +2、是已放行规则的子域 +2、结构规范 +1 | `evaluate()` |
| 阈值决策 | 可信度 ≥ 4 且模式为 auto → 自动放行；否则一律进「待确认」由用户决定 | `autoApproveThreshold` |
| 人工闭环 | 「数据与安全 → 域名安全白名单」顶部列出待确认建议，可单条/全部放行或忽略；忽略后不会被自动恢复 | `whitelist_screen.dart` + `AppState.approve/rejectLearnedDomain` |
| 学习模式 | 关闭 / 仅提示确认（默认）/ 达阈值自动放行 | 设置页「域名规则自动学习」 |

设计参考了业界动态白名单的做法（APWG 的统计学习白名单、WAF 的 URL 自学习：
观察 → 去重 → 校验 → 打分 → 阈值决策 → 入库 → 人工确认）。
受限于端侧无服务端，不使用外部威胁情报/流行度榜单，只用**本地统计信号**，
因此任何自动放行都保留人工确认入口。

> **关于云同步**：无服务端，多设备同步不可实现。日志与日报均只落在本机；
> 「运行日志」页可导出文本自行发送。桌面 Widget、多语言支持同样暂未实现，已预留扩展接口。

### 自定义信息源与订阅（整改 P0 / P1，已完成）

入口：**设置 → 信息源与订阅**。

- 信息源与域名安全白名单相互独立；添加来源只保存配置，不会自动放行网络访问。
- 支持手动添加、路径初判、真实 HTTP 样本识别（RSS / Atom / 网页 / Sitemap）及识别失败后手动指定。
- 一个来源可添加多个入口，入口独立启停、编辑、删除和测试连通性；检测记录最近检查、成功时间与错误。
- 连通性检测只读取最多 64 KiB 样本、12 秒超时且不跟随重定向，不采集文章、不保存正文。
- 订阅方案可组合多个来源，多个订阅可共享同一来源；删除订阅只删除关联，不删除来源。
- 删除来源前展示入口数量及受影响订阅，确认后在事务中删除来源、入口和关联。

实现位于 `models/source_*.dart`、`models/subscription_profile.dart`、
`services/repositories/`、`services/discovery/`、`providers/source_state.dart`、
`providers/subscription_state.dart` 及对应来源/订阅界面。

### 📥 真实内容采集与原始文章存储（整改 P1，已完成）

- 删除 `ai_service.dart` 中按关键词逐个等待 280ms 的虚假检索进度；AI 日报已于 P4 重构为
  基于原始文章数据库编译，不再按关键词凭空生成采集结果。
- 统一采集接口 `Collector`：RSS / Atom（`RssCollector`）、网页正文（`WebpageCollector`）、
  Sitemap 页面发现（`SitemapCollector`）；发现与正文提取是独立的受控步骤。
- `HtmlCleaner` / `ArticleExtractor` / `ContentNormalizer` 负责清洗导航、广告、脚本，
  标准化空白/日期，生成 SHA-256 内容指纹；正文提取失败保留明确状态与错误，绝不由 AI 补写。
- 原始文章 `raw_articles` 与 `article_sources` 独立于日报存储：同一文章跨来源只存一份正文、
  保留全部来源关系；采集时间和原始发布时间分开保存；写入在单事务内完成，网络失败不留部分数据。
- 受限 HTTP 取数：仅 HTTP/HTTPS、结构安全校验、不跟随重定向、超时 15 秒、流式体积上限 2 MiB
  （硬上限 4 MiB）；不携带 API Key / Cookie。信息源注册表与域名安全白名单继续完全独立。
- 界面：信息源详情与入口卡片提供「立即采集」，信息源管理与详情页可独立查看/搜索原始文章。
  当前未配置 P2 规则与预算时，服务层沿用固定默认上限（单入口 20 篇）。

### 🎯 自定义采集规则与资源预算（整改 P2，已完成）

入口：**设置 → 信息源与订阅 → 订阅操作 → 采集规则 / 资源预算**。

- **采集规则**（`CollectionPolicy`，迁移 v8 `collection_policies`）：按订阅/来源/入口配置，优先级为 入口 > 来源 > 订阅，
  再按 `priority` 与更新时间选择；支持包含/排除关键词（AND / OR / NOT 排除）、
  包含/排除正则、内容类型（新闻、技术文章、产品公告、Release、Issue、文档更新、研究报告等）、
  语言、时间窗口（6 小时 / 24 小时 / 3 天 / 7 天 / 自定义范围）与最低相关度。
- **自然语言规则**：本地确定性解析为**可编辑草稿**，必须由用户检查、修改并手动保存；
  草稿会展示实际解析结果与提示，不会直接生效，也不会修改资源预算或安全限制。
- **资源预算**（`ResourceBudget`，迁移 v8 `resource_budgets`）：按 A 单来源限制、B 全局采集限制、
  C AI 编译限制、D 最终日报限制四组独立配置。采集数量、AI 输入/输出 Token、最终输出条数互不混用。
- **预算执行**（`ResourceBudgetManager`）：任务启动时生成不可变快照 `BudgetSnapshot`，
  后续修改预算只影响新任务；请求数、下载字节、文章数、AI Token/调用/费用逐项校验并即时写入
  `budget_daily_usage` 台账；并发任务在同一预算上串行加锁，失败不丢已消耗记录；
  `stop` 到达上限立即停止，`truncate` 按规则相关度与时间优先保留内容，`warn` 仅提示、不能绕过硬上限。
- **独立限制**：采集 100 条、AI 输入 32000 Token、最终输出 15 条是三个独立上限；
  达到限制后 Collector 抛出 `BudgetStopException`，不再发起超额请求。
- **界面展示**：采集任务结束显示计划量、实际量、剩余量与停止原因；资源预算页显示今日执行情况
  （计划 / 实际 / 剩余）并支持每日费用预算与重复事件合并开关。

实现位于 `models/collection_policy.dart`、`models/resource_budget.dart`、
`services/policies/`（`content_filter.dart`、`collection_policy_engine.dart`、`resource_budget_manager.dart`、
`natural_language_policy_parser.dart`）、`services/repositories/policy_repository.dart`、
`services/repositories/budget_repository.dart` 与对应规则/预算界面。

### 🗓️ 订阅方案与多信息源调度（整改 P3，已完成）

入口：**设置 → 信息源与订阅 → 订阅操作 → 定时调度 / 立即执行**。

- **订阅方案字段**（迁移 v9）：`SubscriptionProfile` 持久化 `collection_policy_ids`、`resource_budget_id`、
  `editorial_template_id`；规则创建/删除与预算保存/删除会同步引用并递增 `config_version`。
  从 v8 升级时回填已有规则与预算引用，v1-v8 迁移脚本保持不变。
- **调度配置**（`subscription_schedules`）：支持手动、每日、每周（指定星期）与 `HH:mm` 执行时间，
  网络条件可设为不限或仅 WiFi；可对整个订阅或单个来源独立配置，来源级调度暂停/恢复不影响其他来源与订阅。
- **调度执行**（`SubscriptionScheduler`）：同一调度同一时间槽通过 SQLite 唯一索引原子占位，重复轮询不会重复执行；
  同一订阅的自动/重试/手动任务串行加锁，不同订阅互不阻塞；失败任务默认 5 分钟后重试，最多 2 次；
  手动执行会取消同范围待重试任务并覆盖当前时间槽，仅手动执行单个来源时不会覆盖整个订阅的调度。
- **共享来源**：多套订阅复用同一信息源时共用同一份原始文章存储与来源关联，筛选规则与预算仍按订阅独立生效；
  删除订阅只删除该订阅的关联、调度与执行记录，不删除共享来源。
- **自动触发**：进入主界面后 `SchedulerHost` 每 30 秒检查到期任务，应用从后台恢复时立即补检；
  无网络时跳过且不占用时间槽，仅 WiFi 调度在移动网络下跳过。当前为**应用内调度**，
  应用被系统完全终止后的系统级后台唤醒不在 P3 范围内。
- **界面**：订阅页新增「立即执行」「定时调度」；调度页展示各范围调度状态与最近执行记录（状态、新增文章数、重试次数与错误）。

实现位于 `models/subscription_schedule.dart`、`models/scheduled_task_run.dart`、
`services/repositories/schedule_repository.dart`、`services/scheduling/`（`subscription_scheduler.dart`、
`scheduled_collection_runner.dart`）、`screens/subscription_schedule_screen.dart` 与 `widgets/scheduler_host.dart`。

### 🤖 AI 编译层重构（整改 P4，已完成）

入口：**设置 → AI 编译 → 编译模板**（可设为当前模板、启停、复制、编辑/新建自定义模板、查看最近编译记录与来源追溯）。

新流程：`raw_articles`（真实采集）→ 采集规则/内容过滤 → 事件去重合并（`ArticleDeduplicator`）→ 排序（`ArticleRanker`）
→ Token 预算校验（`ResourceBudgetManager.reserveAi`）→ 提示词构建（`PromptBuilder`）→ 模型调用（`LlmClient`）
→ 输出校验（`EditorialValidator`）→ 渲染 Markdown 写入 `daily_reports`，同时保存 `editorial_runs` 运行记录。

- **只基于真实文章**：AI 输入必须来自原始文章库；任一来源都没有可用文章（或全部来源/规则筛掉）时不会调用模型，
  而是记录失败运行并向用户说明原因；离线兜底明确标注「历史回顾 · 非实时」，不冒充今日新闻。
- **编译模板**（迁移 v10 `editorial_templates`）：内置新闻简报、时间线、深度分析、技术追踪、安全情报、自定义 6 套模板；
  内置模板只读（可复制为自定义再修改）。模板决定整理方式、最大输出条数与最大输出 Token，不改变采集范围与来源校验。
  模板修改会自动递增 `version`，使旧缓存失效。
- **输出校验与追溯**：模型必须按 JSON 输出，每条含标题/摘要/详情/原始文章 ID/来源 URL/发布时间/事实或推断标记/可信度。
  `EditorialValidator` 逐条拒绝引用不存在文章、编造 URL 或编造发布时间的条目（合法但部分无效时保留有效条目并记录拒绝原因），
  解析失败/全部被拒时不写入日报并记录 `rejected` 运行；同一事件被多篇文章引用时合并条目并保留全部来源、细节与观点差异。
- **多来源事件合并**：`ArticleDeduplicator` 按内容指纹、标题相似度与同域/内容相似度聚类，保留簇内全部来源与 URL；
  排序时对多来源印证事件加权，不重复计算事件数量。
- **提示词注入防护**：原始文章放在 `<<<ARTICLE_DATA … ARTICLE_DATA>>>` 数据区内并声明为不可信数据，
  正文中出现的边界标记会被转义，无法逃逸数据区改变系统规则。
- **预算与缓存**：调用前校验输入 Token（超出按排序优先级裁剪正文长度与文章数量）、输出 Token 上限与每日 Token/AI 调用上限；
  缓存键包含订阅、来源配置版本、文章集合指纹、规则与预算快照、Prompt 版本、模板 ID 与版本、模型、日期与关键词，
  修改模板/订阅/文章集合或手动「重新生成」都会重新编译。
- **运行记录**（`editorial_runs`）：记录模板、模型、Prompt 版本、缓存键、状态（完成/失败/被拒/预算不足/已取消）、
  Token 输入输出、文章数/输出数/拒绝数、拒绝与提示信息、逐条来源追溯（`item_trace`），并与日报 `editorial_run_id` 关联；
  删除订阅不会删除历史编译记录（`subscription_id` 置空）。

实现位于 `models/editorial_template.dart`、`models/editorial_item.dart`、`models/editorial_run.dart`、
`services/editorial/`（`article_deduplicator.dart`、`article_ranker.dart`、`prompt_builder.dart`、
`editorial_validator.dart`、`editorial_engine.dart`）、`services/repositories/editorial_repository.dart`、
`providers/editorial_state.dart` 与 `screens/editorial_template_screen.dart`。

## 数据库迁移说明

- **v1**：基础表（`user_keywords` / `daily_reports` / `user_feedback` / `domain_whitelist`）。
- **v2**：个性化增强（`daily_reports.sync_status`、评分表、关键词推荐表）。
- **v3**：FTS5 全文索引（运行时探测，trigram 分词；非静态迁移，由 `_setupFtsIfSupported()` 建虚拟表 + 触发器并保持同步）。
  - 注意：`onCreate` 会逐级应用 v1→v3 全部建表脚本，避免高版本号全新安装时丢失基础表（此前存在该潜在缺陷，已修复）。
  - 新增 `DatabaseService.resetDatabase()` 用于测试隔离 / "清空本地数据"。
- **v4**：智能缓存表 `report_response_cache`（按缓存键存储日报解析结果，LRU 上限 60 条）。配合 `ai_service.dart` 的缓存命中快路径与 `app_state.dart` 的后台预加载，实现"相同输入秒出、省 Token"。
- **v5**：域名白名单自动学习 —— `domain_whitelist` 增加 `source`（builtin/manual/learned）、`status`（active/pending/rejected）、`hit_count`、`trust_score`、`created_at`、`last_seen_at` 六列。
  - 新列**只由 v5 的 ALTER 追加**，v1 建表语句保持原样 —— 否则全新安装时 `onCreate` 依次执行 v1..v5 会因 `duplicate column` 崩溃。
  - 只有 `is_active=1 AND status='active'` 的规则参与放行判定，待确认/已拒绝不生效。
  - 迁移 SQL 抽到 `lib/services/db_migrations.dart`（纯常量、无 Flutter 依赖），可用 `tool/verify_db_v5.dart` 离线回放验证"全新安装"与"v4→v5 升级"两条路径。
- **v6（P0）**：新增 `source_registry`、`source_endpoints`、`subscription_profiles`、`subscription_sources` 四张表及查询索引。入口 URL 唯一；共享来源关联使用复合主键；外键开启并配置级联删除。已发布的 v1-v5 脚本未修改。
  - `test/db_migration_v6_test.dart` 使用真实 SQLite 回放 v5→v6 升级与全新安装，验证旧关键词、日报、白名单数据保留及表结构一致。
- **v7（P1）**：新增 `raw_articles`（`content_hash` 唯一）与 `article_sources`（复合主键、外键级联）及查询索引。原始文章与日报独立；删除来源只移除关联，不删除共享文章。已发布的 v1-v6 脚本未修改。
- **v8（P2）**：新增 `collection_policies`（规则）、`resource_budgets`（预算，按订阅唯一）与
  `budget_daily_usage`（按预算 + 日期 + 来源 + 入口记录的每日消耗台账，含文章、请求、输入/输出 Token、AI 调用与费用）。
  已发布的 v1-v7 脚本未修改。`test/db_migration_v8_test.dart` 使用真实 SQLite 回放 v7→v8 升级与全新安装。
- **v9（P3）**：`subscription_profiles` 追加 `collection_policy_ids`、`resource_budget_id`、`editorial_template_id`
  并回填已有规则/预算引用；新增 `subscription_schedules`（订阅/单来源独立调度，范围唯一索引）与
  `scheduled_task_runs`（任务状态、重试时间、结果统计，`schedule_id + scheduled_slot` 非空唯一索引防止定时任务重复执行）。
  已发布的 v1-v8 脚本未修改。`test/db_migration_v9_test.dart` 使用真实 SQLite 回放 v8→v9 升级与全新安装。
- **v10（P4）**：新增 `editorial_templates`（编译模板）与 `editorial_runs`（编译运行记录：状态、模型、Prompt 版本、
  缓存键、Token 消耗、文章数/输出数/拒绝数、拒绝与提示、逐条来源追溯、关联日报）；`daily_reports` 追加
  `editorial_run_id`、`subscription_id`、`template_id`（旧日报为 NULL 保持兼容）。删除订阅时编译记录保留、
  `subscription_id` 置空。已发布的 v1-v9 脚本未修改。`test/db_migration_v10_test.dart` 使用真实 SQLite 回放 v9→v10 升级与全新安装。

### 历史保留策略（用户自定义）

保留天数**不是**数据库 schema 的一部分，而是存于 `SharedPreferences`（key `retention_days`），
因此无需任何数据库迁移：

| 环节 | 位置 | 说明 |
| ---- | ---- | ---- |
| 持久化 | `preferences_service.dart` `getRetentionDays()` / `saveRetentionDays()` | 默认 30 天；`0` = 永久保留；其余 clamp 到 `1~3650` |
| 清理执行 | `database_service.dart` `purgeExpiredRecords({int? retentionDays})` | 在**事务**中删除 `created_at < now - N 天` 且 **未收藏** 的日报；`0/负数` 直接跳过返回 0；不传参回退默认 30 天 |
| 缓存清理 | `database_service.dart` `purgeExpiredCache({int? retentionDays})` | `report_date` 早于保留期的生成缓存一并删除（`yyyy-MM-dd` 字典序与时间序一致，可直接比较） |
| 状态编排 | `app_state.dart` `loadRetention()` / `setRetentionDays()` / `purgeExpiredNow()` | 修改保留天数后**立即**按新策略清理并刷新历史列表；`bootstrap()` 启动时也会清理一次；清理整体 `try/catch` 兜底，异常不冒泡打断启动 |
| 统计展示 | `database_service.dart` `getStorageStats()` | 设置页"存储与清理"展示条数明细与估算占用 |
| 列表上限 | `app_state.dart` `loadHistory()` | 加载条数跟随保留天数（30~500），避免"永久保留"时单次查询过大 |

收藏（`is_favorite = 1`）的日报**永远不会被清理**，与保留天数无关。

#### ⚠️ 清理顺序约束（易踩坑）

App 开启了 `PRAGMA foreign_keys = ON`，而 `user_feedback` / `report_ratings` 以外键引用
`daily_reports(id)` 且**未声明 `ON DELETE CASCADE`**。因此必须**先删子表、再删父表**：

```text
查出超期且未收藏的日报 id
  → 删除 report_ratings(user_feedback) 中 report_id IN (ids)   ← 子表先删
  → 删除 daily_reports WHERE id IN (ids)                        ← 父表后删
  → 兜底删除遗留孤儿子记录
```

若顺序颠倒，只要待清理的日报带过评分或反馈，SQLite 就会抛
`FOREIGN KEY constraint failed`，而该清理在 `bootstrap()` 中执行，会直接导致启动异常。
`test/retention_test.dart` 中有对应回归用例（构造带评分+反馈的过期日报）守住这条约束。

#### FTS5 能力探测方式

探测 FTS5 **不再使用 `PRAGMA compile_options` 推断**，而是直接尝试创建一张临时
`fts5(trigram)` 虚表、成功后立即删除。原因：部分 SQLite 构建（或以运行时扩展方式加载
FTS5 的情况）不会把 FTS5 列进 `compile_options`，据此判断会误判为"不支持"，
把本可用的全文索引白白降级成 LIKE。

## 项目结构

```
lib/
├── main.dart
├── models/              # DailyReport / ... / Source* / SubscriptionProfile / SubscriptionSchedule / ScheduledTaskRun / RawArticle / CollectionPolicy / ResourceBudget / EditorialTemplate / EditorialItem / EditorialRun
├── providers/
│   ├── app_state.dart              # 原关键词、日报、评分与推荐状态
│   ├── source_state.dart           # P0 信息源状态
│   ├── subscription_state.dart     # P0 订阅状态
│   ├── collection_state.dart       # P1/P2 采集进度、预算快照与原始文章查询状态
│   └── editorial_state.dart        # P4 编译模板与编译记录状态
├── screens/             # Home / ... / SubscriptionManagement / SubscriptionSchedule / RawArticles / CollectionPolicy / ResourceBudget / EditorialTemplate 等
├── services/            # AI / Database / Notification / Preferences / Security / TTS / ShareExport / LLMClient / ApiKey
│   ├── repositories/    # SourceRepository / SubscriptionRepository / ArticleRepository / PolicyRepository / BudgetRepository / ScheduleRepository / EditorialRepository
│   ├── scheduling/      # P3 SubscriptionScheduler / ScheduledCollectionRunner
│   ├── editorial/       # P4 EditorialEngine / PromptBuilder / EditorialValidator / ArticleDeduplicator / ArticleRanker
│   ├── discovery/       # SourceDetector / EndpointInspector
│   ├── collectors/      # P1 CollectorInterface / SafeContentFetcher / RssCollector / WebpageCollector / SitemapCollector / CollectionService
│   ├── policies/        # P2 ContentFilter / CollectionPolicyEngine / ResourceBudgetManager / NaturalLanguagePolicyParser
│   └── extraction/      # P1 HtmlCleaner / ArticleExtractor / ContentNormalizer
└── widgets/             # ReportCard / FeedbackButtons / KeywordChipEditor / SchedulerHost
```

## 安全策略（双重防线）

1. **Dart 层（动态）**：所有 Dio 请求经过 `DomainWhitelistInterceptor`，仅放行 SQLite 白名单表中的域名（后缀匹配 + `re:` 正则）。用户保存 API Key 时，服务商会自动登记到白名单。
2. **防绕过检测**：拦截 IP 直连、非 80/443 端口、`user@host` 欺骗、punycode（`xn--`）域名、形似字符钓鱼（如 `g0v.cn` 伪装 `gov.cn`）。
3. **API Key 安全**：密钥通过 `flutter_secure_storage` 写入系统密钥链 —— Android 使用 Keystore 加密的 `EncryptedSharedPreferences`（AES-256-GCM，主密钥由 Keystore 持有），iOS 使用 Keychain。不落 SQLite、不进日志。
   - **为什么不是"哈希加密"**：哈希（如 SHA-256）是**不可逆单向摘要**，而第三方 API 鉴权要求提交**原始 Key**，只存哈希将无法调用任何服务商。因此这里的正确做法是"系统级可逆加密存储"，而非哈希。
   - **指纹用途**：设置页展示的 `指纹 xxxxxxxx` 是密钥的 SHA-256 前 16 位，仅用于确认"是否还是同一个 Key"（换 Key 后指纹会变），不可反推密钥，也不参与鉴权。
4. **原生层（静态）**：Android `network_security_config.xml` 全局禁用明文流量。
5. **白名单可审查**：「设置 → 数据与安全 → 域名安全白名单」可查看每一条放行规则（域名后缀 / 正则、内置 / 手动 / 自动学习、状态、规则 id、引用次数、可信度），并支持搜索、新增放行、停用、删除，以及处理"学习建议"。
6. **自动学习的边界**：学习只会**建议或放行"用户日报中真实出现过的域名"**，且始终保留人工确认入口；已拒绝的域名不会被自动恢复。可信度来源于本地统计信号，不查询任何外部服务。

## 运行

```bash
flutter pub get
flutter run          # 连接设备或模拟器
flutter analyze      # 静态检查
flutter test         # 单元测试
```

当本机 `flutter_tester` 无法启动（`Unable to connect to flutter_tester process`）
导致 `flutter test` 跑不起来时，可用纯 Dart 脚本做降级验证 —— 它们不依赖 Flutter 引擎：

```bash
dart run tool/verify_parser.dart   # 日报正文 → 新闻条目的解析（标题/摘要/来源归属）
dart run tool/verify_db_v5.dart    # 回放真实迁移 SQL：全新安装 + v4→v5 升级
```

> 若要使用 AI 生成日报：前往「设置 → 第三方 API Key」填入 DeepSeek / Kimi / 智谱等 OpenAI 兼容服务商的 Base URL、模型名与 API Key，然后点击「测试连接」验证即可。

## 个性化闭环流程

```
预输入关键词 ──► AI 检索生成日报 ──► 用户阅读
      ▲                              │
      │                   👍更多 / 👎更少 / ⭐评分 / 📢朗读 / 🔗分享
      │                              │
      └────── 权重动态调整 ◄──── 反馈入库(SQLite)
```

- 反馈权重：`like +1 / dislike -1 / more +2 / less -2`，权重限制在 `[-10, 20]`
- 权重高的关键词在生成日报时优先传给 AI
- 历史页提供"本期关注焦点"复盘与关键词频率趋势条
