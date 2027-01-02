import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../core/log.dart';
import '../services/database_service.dart';
import '../services/maintenance/data_maintenance_service.dart';

/// 数据管理页面状态（§7.2 F）：预览 → 确认 → 清理 / 导出 / 备份恢复。
class DataManagementState extends ChangeNotifier {
  DataManagementState({
    DataMaintenanceService? service,
    Future<Database>? database,
  })  : _injectedService = service,
        _databaseFuture = database;

  final DataMaintenanceService? _injectedService;
  Future<Database>? _databaseFuture;

  Future<DataMaintenanceService> get _service async =>
      _injectedService ??
      DataMaintenanceService(
          await (_databaseFuture ??= DatabaseService.instance.database));

  MaintenancePreview _preview = const MaintenancePreview();
  String? _status;
  Object? _error;
  RestoreReport? _lastRestoreReport;
  int _retentionDays = 30;

  MaintenancePreview get preview => _preview;
  String? get status => _status;
  Object? get error => _error;
  RestoreReport? get lastRestoreReport => _lastRestoreReport;
  int get retentionDays => _retentionDays;

  set retentionDays(int days) {
    _retentionDays = days.clamp(1, 3650);
    notifyListeners();
  }

  DateTime get cutoff =>
      DateTime.now().toUtc().subtract(Duration(days: _retentionDays));

  Future<void> refreshPreview() async {
    try {
      _preview = await (await _service).preview(cutoff: cutoff);
      _error = null;
      notifyListeners();
    } catch (e, st) {
      AppLog.fail(Layers.state, 'DataManagementState.refreshPreview', e, st);
      _error = e;
      notifyListeners();
    }
  }

  /// 执行清理前必须二次确认；清理完成后重新预览。
  Future<MaintenancePreview> confirmCleanup({
    required bool clearOldReports,
    required bool clearOldArticles,
  }) async {
    try {
      final removed = await (await _service).cleanup(
        confirm: true,
        cutoff: cutoff,
        clearOldReports: clearOldReports,
        clearOldArticles: clearOldArticles,
      );
      _status = '已清理 ${removed.total} 条过期记录';
      await refreshPreview();
      return removed;
    } catch (e, st) {
      AppLog.fail(Layers.state, 'DataManagementState.confirmCleanup', e, st);
      _error = e;
      notifyListeners();
      rethrow;
    }
  }

  Future<String> exportNews({DateTime? since, String? categoryId}) async {
    try {
      final json = await (await _service)
          .exportNewsJson(since: since, categoryId: categoryId);
      _status = '已生成新闻导出 JSON（${json.length} 字符）';
      notifyListeners();
      return json;
    } catch (e, st) {
      AppLog.fail(Layers.state, 'DataManagementState.exportNews', e, st);
      _error = e;
      notifyListeners();
      rethrow;
    }
  }

  Future<String> exportBackup() async {
    try {
      final json = await (await _service).exportBackupJson();
      _status = '已生成全库备份（${json.length} 字符）';
      notifyListeners();
      return json;
    } catch (e, st) {
      AppLog.fail(Layers.state, 'DataManagementState.exportBackup', e, st);
      _error = e;
      notifyListeners();
      rethrow;
    }
  }

  Future<void> writeBackupToFile(String path, String content) async {
    await File(path).writeAsString(content, encoding: utf8);
    _status = '备份已写入 $path';
    notifyListeners();
  }

  /// 从 JSON 备份恢复；默认合并导入，完整恢复需显式指定 [RestoreMode.full]。
  Future<RestoreReport> restoreFromJson(
    String content, {
    RestoreMode mode = RestoreMode.merge,
  }) async {
    try {
      final service = await _service;
      final report = mode == RestoreMode.full
          ? await service.fullRestore(content)
          : await service.mergeImport(content);
      _lastRestoreReport = report;
      _status = report.summary;
      await refreshPreview();
      return report;
    } catch (e, st) {
      AppLog.fail(Layers.state, 'DataManagementState.restoreFromJson', e, st);
      _error = e;
      notifyListeners();
      rethrow;
    }
  }
}
