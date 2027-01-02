import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../core/log.dart';
import '../services/database_service.dart';
import '../services/observability/task_observability_service.dart';

/// 运行可观测性页面状态（§7.2 E）。
class ObservabilityState extends ChangeNotifier {
  ObservabilityState({
    TaskObservabilityService? service,
    Future<Database>? database,
  })  : _injectedService = service,
        _databaseFuture = database;

  final TaskObservabilityService? _injectedService;
  Future<Database>? _databaseFuture;

  Future<TaskObservabilityService> get _service async =>
      _injectedService ??
      TaskObservabilityService(
          await (_databaseFuture ??= DatabaseService.instance.database));

  ObservabilitySnapshot _snapshot = const ObservabilitySnapshot();
  Object? _error;

  ObservabilitySnapshot get snapshot => _snapshot;
  Object? get error => _error;

  Future<void> refresh() async {
    try {
      _snapshot = await (await _service).collect();
      _error = null;
      notifyListeners();
    } catch (e, st) {
      AppLog.fail(Layers.state, 'ObservabilityState.refresh', e, st);
      _error = e;
      notifyListeners();
    }
  }
}
