import 'package:flutter/foundation.dart';

import '../core/log.dart';
import '../models/editorial_run.dart';
import '../models/editorial_template.dart';
import '../services/database_service.dart';
import '../services/preferences_service.dart';
import '../services/repositories/editorial_repository.dart';

/// 编译模板与编译运行记录状态（与 AppState / SourceState / CollectionState 分离）。
class EditorialState extends ChangeNotifier {
  EditorialState({EditorialRepository? repository})
    : _injectedRepository = repository;

  final EditorialRepository? _injectedRepository;
  Future<EditorialRepository>? _repositoryFuture;
  Future<EditorialRepository> get _repository {
    final injected = _injectedRepository;
    if (injected != null) return Future.value(injected);
    return _repositoryFuture ??= _openRepository();
  }

  Future<EditorialRepository> _openRepository() async =>
      EditorialRepository(await DatabaseService.instance.database);

  List<EditorialTemplate> _templates = [];
  List<EditorialRun> _runs = [];
  String _activeTemplateId = EditorialTemplate.newsBriefTemplateId;
  bool _loading = false;
  bool _mutating = false;
  Object? _error;

  List<EditorialTemplate> get templates => List.unmodifiable(_templates);
  List<EditorialRun> get runs => List.unmodifiable(_runs);
  String get activeTemplateId => _activeTemplateId;
  bool get loading => _loading;
  bool get mutating => _mutating;
  Object? get error => _error;

  EditorialTemplate? get activeTemplate {
    for (final t in _templates) {
      if (t.templateId == _activeTemplateId) return t;
    }
    return _templates.isEmpty ? null : _templates.first;
  }

  Future<void> load() async {
    if (_loading) return;
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final repo = await _repository;
      _templates = await repo.getTemplates();
      _runs = await repo.listRuns(limit: 30);
      try {
        final saved = await PreferencesService.instance
            .getActiveEditorialTemplateId();
        if (_templates.any((t) => t.templateId == saved)) {
          _activeTemplateId = saved;
        }
      } catch (e, st) {
        AppLog.fail(Layers.state, 'EditorialState.load·读取当前模板', e, st);
      }
    } catch (e, st) {
      _error = e;
      AppLog.fail(Layers.state, 'EditorialState.load', e, st);
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  /// 设为当前编译模板（下次生成日报使用）
  Future<void> setActiveTemplate(String templateId) async {
    final repo = await _repository;
    final template = await repo.getTemplate(templateId);
    if (template == null) throw StateError('模板不存在');
    if (!template.enabled) {
      throw StateError('模板已停用，请先启用后再设为当前模板');
    }
    await PreferencesService.instance.setActiveEditorialTemplateId(templateId);
    _activeTemplateId = templateId;
    notifyListeners();
  }

  Future<EditorialTemplate> createCustom({
    required String name,
    String description = '',
    required String systemPrompt,
    int maxOutputItems = 15,
    int maxOutputTokens = 2000,
  }) => _mutate('createCustom', () async {
    final repo = await _repository;
    final created = await repo.createCustom(
      name: name,
      description: description,
      systemPrompt: systemPrompt,
      maxOutputItems: maxOutputItems,
      maxOutputTokens: maxOutputTokens,
    );
    await _reload(repo);
    return created;
  });

  Future<void> updateTemplate(EditorialTemplate template) =>
      _mutate('updateTemplate', () async {
        final repo = await _repository;
        await repo.updateTemplate(template);
        await _reload(repo);
      });

  Future<EditorialTemplate> duplicateAsCustom(
    EditorialTemplate source, {
    required String name,
  }) => _mutate('duplicateAsCustom', () async {
    final repo = await _repository;
    final created = await repo.duplicateAsCustom(source, name: name);
    await _reload(repo);
    return created;
  });

  Future<void> setEnabled(String templateId, bool enabled) =>
      _mutate('setEnabled', () async {
        final repo = await _repository;
        await repo.setEnabled(templateId, enabled);
        await _reload(repo);
      });

  Future<void> deleteTemplate(String templateId) =>
      _mutate('deleteTemplate', () async {
        final repo = await _repository;
        await repo.deleteTemplate(templateId);
        await _reload(repo);
      });

  Future<void> refreshRuns() async {
    try {
      final repo = await _repository;
      _runs = await repo.listRuns(limit: 30);
      notifyListeners();
    } catch (e, st) {
      AppLog.fail(Layers.state, 'EditorialState.refreshRuns', e, st);
    }
  }

  Future<void> _reload(EditorialRepository repo) async {
    _templates = await repo.getTemplates();
    _runs = await repo.listRuns(limit: 30);
  }

  Future<T> _mutate<T>(String operation, Future<T> Function() action) async {
    if (_mutating) throw StateError('正在处理上一个操作，请稍候');
    _mutating = true;
    _error = null;
    notifyListeners();
    try {
      return await AppLog.trace(
        Layers.state,
        'EditorialState.$operation',
        action,
      );
    } catch (e, st) {
      _error = e;
      AppLog.fail(Layers.state, 'EditorialState.$operation', e, st);
      rethrow;
    } finally {
      _mutating = false;
      notifyListeners();
    }
  }
}
