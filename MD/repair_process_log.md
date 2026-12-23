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

## 后续阶段事件记录位置

P2 及之后的事件将按相同编号规则（E-19 起）继续追加到「事件总览」与「阶段明细」。
