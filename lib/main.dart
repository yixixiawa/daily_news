import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'app/app_dependencies.dart';
import 'core/log.dart';
import 'providers/agent_task_state.dart';
import 'providers/app_state.dart';
import 'providers/category_state.dart';
import 'providers/collection_state.dart';
import 'providers/data_management_state.dart';
import 'providers/editorial_state.dart';
import 'providers/event_state.dart';
import 'providers/observability_state.dart';
import 'providers/source_state.dart';
import 'providers/subscription_state.dart';
import 'providers/subscription_upgrade_state.dart';
import 'screens/home_screen.dart';
import 'screens/onboarding_screen.dart';
import 'services/notification_service.dart';
import 'services/preferences_service.dart';
import 'widgets/scheduler_host.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 初始化跨层调用日志（输出到控制台 + 应用文档目录 app_debug.log）
  await AppLog.init();
  AppLog.info(Layers.ui, 'App 启动');

  // 初始化本地通知（内部有异常兜底，失败不阻断启动）
  await NotificationService.instance.initialize();

  // 应用级依赖组装：唯一 TaskQueue / TaskExecutor / TaskOrchestrator 实例
  final dependencies = await AppDependencies.initialize();
  runApp(DailyNewsApp(dependencies: dependencies));
}

class DailyNewsApp extends StatelessWidget {
  const DailyNewsApp({super.key, required this.dependencies});

  final AppDependencies dependencies;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<AppDependencies>.value(value: dependencies),
        ChangeNotifierProvider(create: (_) => AppState()..bootstrap()),
        ChangeNotifierProvider(create: (_) => SourceState()),
        ChangeNotifierProvider(create: (_) => SubscriptionState()),
        ChangeNotifierProvider(
          create: (_) => CollectionState(orchestrator: dependencies.orchestrator),
        ),
        ChangeNotifierProvider(create: (_) => CategoryState()..load()),
        ChangeNotifierProvider(create: (_) => EditorialState()),
        ChangeNotifierProvider(
          create: (_) => AgentTaskState(
            orchestrator: dependencies.orchestrator,
            database: Future.value(dependencies.db),
            recoveryCallback: dependencies.agentOrchestrator.recoverInterrupted,
            onConfigUpdated: dependencies.agentOrchestrator.reconfigure,
          ),
        ),
        ChangeNotifierProvider(create: (_) => EventState()),
        ChangeNotifierProvider(create: (_) => ObservabilityState()),
        ChangeNotifierProvider(create: (_) => DataManagementState()),
        ChangeNotifierProvider(create: (_) => SubscriptionUpgradeState()),
      ],
      child: const _AppShell(),
    );
  }
}

/// 应用外壳：主题随 AppState 变化重建
///
/// 主题模式持久化在 SharedPreferences，默认 `system` —— 即跟随系统明暗交替；
/// 用户也可在「设置 → 外观」强制浅色 / 深色。
class _AppShell extends StatelessWidget {
  const _AppShell();

  @override
  Widget build(BuildContext context) {
    final mode = AppThemeMode.toThemeMode(context.watch<AppState>().themeMode);
    return MaterialApp(
      title: '个性化早晨日报',
      debugShowCheckedModeBanner: false,
      themeMode: mode,
      theme: _buildTheme(Brightness.light),
      darkTheme: _buildTheme(Brightness.dark),
      home: const _RootRedirect(),
    );
  }
}

/// 统一构造浅色 / 深色主题（Material 3，同一 seed 保证两套配色协调）
ThemeData _buildTheme(Brightness brightness) {
  const seed = Color(0xFF4F6AF6);
  final scheme = ColorScheme.fromSeed(seedColor: seed, brightness: brightness);
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    appBarTheme: AppBarTheme(
      centerTitle: false,
      elevation: 0,
      scrolledUnderElevation: 1,
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    // 提高正文可读性
    textTheme: Typography.material2021().black.apply(
      bodyColor: scheme.onSurface,
      displayColor: scheme.onSurface,
    ),
  );
}

/// 启动路由：首次启动进入引导页，完成后切换到主界面
///
/// 使用 bool 三态（null = 判定中）驱动，避免 FutureBuilder 复用 future
/// 带来的缓存问题，同时保证 setState 回调是同步的。
class _RootRedirect extends StatefulWidget {
  const _RootRedirect();

  @override
  State<_RootRedirect> createState() => _RootRedirectState();
}

class _RootRedirectState extends State<_RootRedirect> {
  bool? _onboarded; // null：正在判定；true：主界面；false：引导页

  @override
  void initState() {
    super.initState();
    _checkOnboarding();
  }

  Future<void> _checkOnboarding() async {
    var done = false;
    try {
      done = await PreferencesService.instance.isOnboardingDone();
    } catch (e, st) {
      // 读取失败时按「未完成」处理（进引导页），绝不停留在判定中的转圈态
      AppLog.fail(Layers.ui, 'RootRedirect·读取引导标记', e, st);
    }
    if (!mounted) return;
    // 注意：setState 回调必须是同步的，不能返回 Future
    setState(() {
      _onboarded = done;
    });
  }

  /// 引导完成：落盘标记 + 按用户自定义时间设置定时推送 + 跳转主界面
  ///
  /// 健壮性：跳转是最后一步且**无条件执行**，写盘/通知失败只记日志，
  /// 绝不因为某个子步骤异常而让用户卡在引导页。
  Future<void> _completeOnboarding(TimeOfDay pushTime) async {
    AppLog.enter(Layers.ui, 'RootRedirect·完成引导');
    bool done = false;
    try {
      await PreferencesService.instance.setOnboardingDone(true);
      done = true;
    } catch (e, st) {
      AppLog.fail(Layers.ui, 'RootRedirect·写入引导标记', e, st);
      // 写盘失败时至少保证本次会话能进入主页（下次启动会重新引导）
    }
    try {
      await PreferencesService.instance.savePushTime(pushTime);
    } catch (e, st) {
      AppLog.fail(Layers.ui, 'RootRedirect·保存推送时间', e, st);
    }

    // 通知相关操作全部位于 try/catch 内部，任何失败都不阻断跳转
    try {
      final enabled = await PreferencesService.instance.isPushEnabled();
      if (enabled) {
        await NotificationService.instance.scheduleDailyReport(
          hour: pushTime.hour,
          minute: pushTime.minute,
        );
      }
    } catch (e, st) {
      AppLog.fail(Layers.ui, 'RootRedirect·设置定时推送', e, st);
    }

    if (!mounted) return;
    setState(() {
      _onboarded = true;
    });
    AppLog.exit(Layers.ui, 'RootRedirect·完成引导', '落盘=$done');
  }

  @override
  Widget build(BuildContext context) {
    final onboarded = _onboarded;
    if (onboarded == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!onboarded) {
      return OnboardingScreen(onFinished: _completeOnboarding);
    }
    return SchedulerHost(
      schedulerFactory: () async =>
          context.read<AppDependencies>().bridge.scheduler,
      child: HomeScreen(onResetOnboarding: _checkOnboarding),
    );
  }
}
