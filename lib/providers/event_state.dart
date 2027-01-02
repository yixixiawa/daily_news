import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../core/log.dart';
import '../models/events/news_event.dart';
import '../services/database_service.dart';
import '../services/events/event_aggregation_service.dart';
import '../services/repositories/event_repository.dart';

/// 事件聚合页面状态（§6.3 / §7.2 E）。
class EventState extends ChangeNotifier {
  EventState({
    EventRepository? repository,
    EventAggregationService? aggregation,
    Future<Database>? database,
  })  : _injectedRepository = repository,
        _injectedAggregation = aggregation,
        _databaseFuture = database;

  final EventRepository? _injectedRepository;
  final EventAggregationService? _injectedAggregation;
  Future<Database>? _databaseFuture;

  Future<Database> get _database =>
      _databaseFuture ??= DatabaseService.instance.database;

  Future<EventRepository> get _repository async =>
      _injectedRepository ?? EventRepository(await _database);

  Future<EventAggregationService> get _aggregation async =>
      _injectedAggregation ??
      EventAggregationService(
        db: await _database,
        repository: await _repository,
      );

  List<Map<String, Object?>> _events = [];
  List<Map<String, Object?>> _selectedEventArticles = [];
  List<EventMergeAudit> _audits = [];
  String? _selectedEventId;
  AggregationResult? _lastAggregation;
  Object? _error;
  bool _busy = false;

  List<Map<String, Object?>> get events => List.unmodifiable(_events);
  List<Map<String, Object?>> get selectedEventArticles =>
      List.unmodifiable(_selectedEventArticles);
  List<EventMergeAudit> get audits => List.unmodifiable(_audits);
  String? get selectedEventId => _selectedEventId;
  AggregationResult? get lastAggregation => _lastAggregation;
  Object? get error => _error;
  bool get busy => _busy;

  Future<void> load({int limit = 30, int offset = 0}) async {
    try {
      final repo = await _repository;
      _events = await repo.listEvents(limit: limit, offset: offset);
      _audits = await repo.listAudits();
      if (_selectedEventId != null) {
        _selectedEventArticles = await repo.listEventArticles(_selectedEventId!);
      }
      notifyListeners();
    } catch (e, st) {
      AppLog.fail(Layers.state, 'EventState.load', e, st);
      _error = e;
      notifyListeners();
    }
  }

  Future<void> selectEvent(String eventId) async {
    _selectedEventId = eventId;
    try {
      _selectedEventArticles = await (await _repository).listEventArticles(eventId);
      notifyListeners();
    } catch (e, st) {
      AppLog.fail(Layers.state, 'EventState.selectEvent', e, st);
      _error = e;
      notifyListeners();
    }
  }

  Future<AggregationResult> aggregate({String topic = ''}) async {
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      final result = await (await _aggregation).aggregate(topic: topic);
      _lastAggregation = result;
      await load();
      return result;
    } catch (e, st) {
      AppLog.fail(Layers.state, 'EventState.aggregate', e, st);
      _error = e;
      notifyListeners();
      rethrow;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> mergeEvents(
    String sourceEventId,
    String targetEventId, {
    String reason = '用户手动合并',
  }) async {
    try {
      await (await _repository).mergeEvents(
        sourceEventId,
        targetEventId,
        reason: reason,
        actor: MergeAuditActor.user,
      );
      await load();
    } catch (e, st) {
      AppLog.fail(Layers.state, 'EventState.mergeEvents', e, st);
      _error = e;
      notifyListeners();
    }
  }

  Future<String> splitArticle(
    String articleId, {
    String? targetEventId,
    String? newEventTitle,
    String reason = '用户手动拆分',
  }) async {
    try {
      final id = await (await _repository).splitArticle(
        articleId,
        targetEventId: targetEventId,
        newEventTitle: newEventTitle,
        reason: reason,
        actor: MergeAuditActor.user,
      );
      await load();
      return id;
    } catch (e, st) {
      AppLog.fail(Layers.state, 'EventState.splitArticle', e, st);
      _error = e;
      notifyListeners();
      rethrow;
    }
  }
}
