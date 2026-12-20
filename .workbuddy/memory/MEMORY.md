# Daily_news 项目长期笔记

## 项目定位

- **个人业余练手项目**（有实际需求驱动，无商业用途），不需要为"别人接手"维护文档，
  文档只要对"自己下次回来继续做"有用即可。
- **支持平台：Android / iOS（移动端）**。明确不适配桌面端 —— `windows/` 平台目录
  已移入 `.trash/windows-20261021/`；若要重新生成：`flutter create --platforms=windows .`。

## 技术栈约定

- 框架：Flutter 3.x，Material 3，自动跟随系统日/夜模式。
- 状态管理：Provider（`ChangeNotifier`），业务逻辑集中在 `AppState`。
- 本地存储：sqflite；数据库版本号 `_dbVersion` 递增并通过 `migrations` 映射做增量升级。
- 网络：Dio + `DomainWhitelistInterceptor` 强制白名单校验；新增 AI 服务商时通过 `ApiKeyService.save()` 自动把域名加入白名单。
- AI 生成：优先使用用户配置的 OpenAI 兼容第三方 API（DeepSeek / Kimi / 智谱等），通过 `LlmClient.complete()` 调用；MCP 网关方案可保留但当前未走主流程。
- 密钥：API Key 仅通过 `flutter_secure_storage` 写入系统密钥链，不进 SQLite、不进日志。
  **不可改成哈希存储**——第三方 API 鉴权需提交原始 Key，哈希不可逆会导致无法调用；
  需要"确认是否同一个 Key"时用 `ApiKeyService.fingerprint()`（SHA-256 前 16 位）展示。
- 日志：跨层调用统一走 `lib/core/log.dart`（`AppLog` + `Layers`），控制台 + `app_debug.log`；
  排查时搜 `[ERROR]` 并按 `[LAYER]` 定位层级。应用内可在「设置 → 运行日志」查看/复制/清空。

## 关键扩展点

- 新增功能插件后，优先在 `flutter analyze` 通过并确认无额外 Gradle / 原生配置即可上 MuMu 验证。
- `AiService.generateDailyReportStream()` 是生成日报的唯一入口，支持进度、去重、离线兜底、智能缓存（`forceRefresh` 可强制刷新）。
- 推送相关配置统一走 `PreferencesService`；通知调度在 `NotificationService`，已处理静默时段顺延。
- 日报导出使用 `pdf`（纯 Dart 生成 PDF）+ `share_plus` 分享，避免 `printing` 插件的原生复杂度。
- **智能缓存与预加载（v4 新增）**：`report_response_cache` 表按 `md5(日期+排序关键词+模型)` 缓存解析结果；`AppState._maybePreload()` 在启动/WiFi 下后台生成今日日报入库，打开即看。缓存键随关键词/模型变化而失效。
- 依赖 `connectivity_plus`（^6.0.0）：`Connectivity().checkConnectivity()` 返回 `List<ConnectivityResult>`（非单值），判定需 `.contains(ConnectivityResult.wifi/ethernet)`。
- **日报结构化展示**：`ReportParser.parse()` 把 Markdown 正文切成 `NewsItem` 列表（`## ` 分小节、列表符号切条），
  首页渲染 `NewsItemCard`，点击跳 `NewsDetailScreen`（正文/来源/朗读/追问）。`AppState.todayItems` 缓存解析结果。
- **TtsService 状态共享**：用 `ValueNotifier<bool> speaking`，UI 通过 `ValueListenableBuilder` 监听，
  不要在页面里各自维护布尔量（多页面会不同步）。
- **启动链路健壮性约定**：`AppState.bootstrap()` 必须逐步隔离 try/catch；引导页的完成动作必须
  无条件回调跳转。曾因"一条 try 包到底 + 强制前置条件"导致用户卡在引导页第二步。
- **数据层保持纯 Dart**：`DatabaseService` 不 import `flutter/foundation`（调试输出用 `_dbLog()` +
  assert）；迁移 SQL 抽到 `lib/services/db_migrations.dart`。这样可用 sqflite_common_ffi 离线回放
  验证迁移，不必依赖 Flutter 引擎。
- **迁移写法铁律**：新列只在高版本 ALTER 中追加，**不要**写进 v1 的 CREATE TABLE ——
  onCreate 会依次执行 v1..vN，写进去必然 duplicate column 崩溃。
- **自动学习白名单**：`WhitelistLearningService`（一票否决 + 加权打分 + 阈值）→ pending 待确认 →
  用户在白名单页放行/忽略；已拒绝的域名不会被自动恢复。只有 `is_active=1 AND status='active'`
  参与放行。
- **flutter test 环境故障降级**：若本机报 `Unable to connect to flutter_tester process`，
  用 `dart run tool/verify_parser.dart` / `tool/verify_db_v5.dart` 做纯 Dart 验证
  （需 `env "PROGRAMFILES=..." "PROGRAMFILES(X86)=..."`，否则 dart.exe 直接退出）。
- **响应式布局约定**：使用 `lib/core/responsive.dart`（`wideBreakpoint = 720`）。
  目标不是桌面窗口（项目不做桌面端），而是 **iPad 横屏 / Android 平板 / 折叠屏展开态**。
  - 只保留两个 API：`wideBreakpoint` 常量 + `maxWidth(c, child)`（大屏居中限宽 760）。
  - 结构分歧大的页面（首页、详情页）不套通用容器，直接 `LayoutBuilder` +
    `Responsive.wideBreakpoint` 内联判断，否则通用封装比内联还绕。
  - 已覆盖 `home_screen`（左列表 / 右正文）、`news_detail_screen`（左正文 / 右元信息）、
    `settings_screen`、`whitelist_screen`（后两者只用 `maxWidth`）。

## 未实现 / 受限

- **云同步**：无服务端，无法实现（README 已注明）。
- 桌面 Widget、多语言 i18n：未实现，仅预留扩展点。
