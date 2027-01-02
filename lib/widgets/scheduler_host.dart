import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../app/app_dependencies.dart';
import '../core/log.dart';
import '../models/subscription_schedule.dart';
import '../services/scheduling/subscription_scheduler.dart';

typedef SchedulerFactory = Future<SubscriptionScheduler> Function();
typedef NetworkConditionProvider = Future<NetworkCondition> Function();

/// 读取当前网络条件：WiFi/以太网视为不限流量，移动网络为 mobile，
/// 无网络为 none；探测失败时保守按无网络处理，不触发采集。
Future<NetworkCondition> defaultNetworkConditionProvider() async {
  try {
    final results = await Connectivity().checkConnectivity();
    if (results.contains(ConnectivityResult.wifi) ||
        results.contains(ConnectivityResult.ethernet)) {
      return NetworkCondition.wifi;
    }
    if (results.contains(ConnectivityResult.mobile)) {
      return NetworkCondition.mobile;
    }
    if (results.contains(ConnectivityResult.none) || results.isEmpty) {
      return NetworkCondition.none;
    }
    // 其他链路（如 VPN）按移动网络保守处理：普通调度可执行，仅 WiFi 调度跳过。
    return NetworkCondition.mobile;
  } catch (e, st) {
    AppLog.fail(Layers.collector, 'defaultNetworkConditionProvider', e, st);
    return NetworkCondition.none;
  }
}

/// 应用内定时调度宿主：在进入主界面后周期检查到期任务，应用从后台恢复时立即补检。
///
/// 去重、暂停、重试与任务锁全部由 [SubscriptionScheduler] 与数据库唯一索引保证；
/// 这里只负责触发时机与网络条件探测，不生成任何采集结果。
class SchedulerHost extends StatefulWidget {
  const SchedulerHost({
    super.key,
    required this.child,
    this.interval = const Duration(seconds: 30),
    this.schedulerFactory,
    this.networkProvider,
    this.clock,
  });

  final Widget child;
  final Duration interval;
  final SchedulerFactory? schedulerFactory;
  final NetworkConditionProvider? networkProvider;
  final DateTime Function()? clock;

  @override
  State<SchedulerHost> createState() => _SchedulerHostState();
}

class _SchedulerHostState extends State<SchedulerHost>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _checking = false;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startTimer();
    WidgetsBinding.instance.addPostFrameCallback((_) => _tick());
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) return;
    if (state == AppLifecycleState.resumed) {
      _startTimer();
      _tick();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(widget.interval, (_) => _tick());
  }

  Future<void> _tick() async {
    if (_checking || _disposed) return;
    _checking = true;
    // 在异步间隙前读取依赖，避免跨 async gap 使用 BuildContext；
    // 生产路径复用 Composition Root 的调度器（已注入统一队列），
    // 缺失注入时 fail-fast，不再自建无队列的直连调度器。
    final factory = widget.schedulerFactory;
    final defaultScheduler =
        factory == null ? context.read<AppDependencies>().bridge.scheduler : null;
    try {
      final network =
          await (widget.networkProvider ?? defaultNetworkConditionProvider)();
      if (network == NetworkCondition.none) return;
      final scheduler = factory != null ? await factory() : defaultScheduler!;
      final runs = await scheduler.runDue(
        widget.clock?.call() ?? DateTime.now(),
        network: network,
      );
      if (runs.isNotEmpty) {
        AppLog.info(Layers.collector, 'SchedulerHost 自动处理 ${runs.length} 个任务');
      }
    } catch (e, st) {
      AppLog.fail(Layers.collector, 'SchedulerHost.tick', e, st);
    } finally {
      _checking = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
