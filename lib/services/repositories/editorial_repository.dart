import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../core/ids.dart';
import '../../core/log.dart';
import '../../models/editorial_run.dart';
import '../../models/editorial_template.dart';

/// 编译模板与编译运行记录 Repository。
///
/// - 内置模板按需惰性写入（INSERT OR IGNORE），不覆盖用户已有修改；
/// - 内置模板只允许启停，不允许直接改写提示词，避免与代码默认定义漂移；
/// - 运行记录独立保存，模板删除后历史记录仍可查看。
class EditorialRepository {
  EditorialRepository(this._db);

  final Database _db;

  Future<void> ensureDefaults() async {
    final defaults = EditorialTemplate.defaults();
    await _db.transaction((txn) async {
      for (final tpl in defaults) {
        await txn.insert(
          'editorial_templates',
          tpl.toMap(),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
    });
  }

  Future<List<EditorialTemplate>> getTemplates({
    bool includeDisabled = true,
  }) async {
    return AppLog.trace(
      Layers.db,
      'EditorialRepository.getTemplates',
      () async {
        await ensureDefaults();
        final rows = await _db.query('editorial_templates');
        final list = rows.map(EditorialTemplate.fromMap).toList();
        final order = [
          for (final tpl in EditorialTemplate.defaults()) tpl.templateId,
        ];
        int rank(EditorialTemplate t) {
          final i = order.indexOf(t.templateId);
          return i < 0 ? order.length : i;
        }

        list.sort((a, b) {
          final byBuiltin = rank(a).compareTo(rank(b));
          if (byBuiltin != 0) return byBuiltin;
          return b.updatedAt.compareTo(a.updatedAt);
        });
        return [
          for (final t in list)
            if (includeDisabled || t.enabled) t,
        ];
      },
    );
  }

  Future<EditorialTemplate?> getTemplate(String templateId) async {
    await ensureDefaults();
    final rows = await _db.query(
      'editorial_templates',
      where: 'template_id = ?',
      whereArgs: [templateId],
      limit: 1,
    );
    return rows.isEmpty ? null : EditorialTemplate.fromMap(rows.first);
  }

  Future<EditorialTemplate> createCustom({
    required String name,
    String description = '',
    required String systemPrompt,
    String outputSchema = EditorialTemplate.defaultOutputSchema,
    int maxOutputItems = 15,
    int maxOutputTokens = 2000,
    bool enabled = true,
  }) async {
    final now = DateTime.now().toUtc();
    final template = EditorialTemplate(
      templateId: newLocalId('tpl'),
      name: name.trim(),
      description: description.trim(),
      systemPrompt: systemPrompt.trim(),
      outputSchema: outputSchema,
      maxOutputItems: maxOutputItems,
      maxOutputTokens: maxOutputTokens,
      enabled: enabled,
      isBuiltin: false,
      createdAt: now,
      updatedAt: now,
    );
    template.validate();
    await AppLog.trace(Layers.db, 'EditorialRepository.createCustom', () async {
      await _db.insert('editorial_templates', template.toMap());
    }, detail: template.templateId);
    return template;
  }

  /// 复制任意模板为新的自定义模板（内置模板的推荐修改方式）。
  Future<EditorialTemplate> duplicateAsCustom(
    EditorialTemplate source, {
    required String name,
  }) => createCustom(
    name: name,
    description: source.description,
    systemPrompt: source.systemPrompt,
    outputSchema: source.outputSchema,
    maxOutputItems: source.maxOutputItems,
    maxOutputTokens: source.maxOutputTokens,
  );

  Future<void> updateTemplate(EditorialTemplate template) async {
    if (template.isBuiltin) {
      throw StateError('内置模板不可修改，请复制为自定义模板后再编辑');
    }
    template.validate();
    await AppLog.trace(
      Layers.db,
      'EditorialRepository.updateTemplate',
      () async {
        final changed = await _db.update(
          'editorial_templates',
          template.copyWith(bumpVersion: true).toMap(),
          where: 'template_id = ?',
          whereArgs: [template.templateId],
        );
        if (changed == 0) throw StateError('模板不存在或已被删除');
      },
      detail: template.templateId,
    );
  }

  Future<void> setEnabled(String templateId, bool enabled) async {
    await AppLog.trace(Layers.db, 'EditorialRepository.setEnabled', () async {
      final changed = await _db.update(
        'editorial_templates',
        {
          'enabled': enabled ? 1 : 0,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        where: 'template_id = ?',
        whereArgs: [templateId],
      );
      if (changed == 0) throw StateError('模板不存在或已被删除');
    }, detail: '$templateId=$enabled');
  }

  Future<int> deleteTemplate(String templateId) async {
    final template = await getTemplate(templateId);
    if (template == null) return 0;
    if (template.isBuiltin) {
      throw StateError('内置模板不可删除，可将其停用');
    }
    return _db.delete(
      'editorial_templates',
      where: 'template_id = ?',
      whereArgs: [templateId],
    );
  }

  // ---------------- 编译运行记录 ----------------

  Future<void> insertRun(EditorialRun run) async {
    await AppLog.trace(Layers.db, 'EditorialRepository.insertRun', () async {
      await _db.insert(
        'editorial_runs',
        run.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }, detail: run.runId);
  }

  Future<void> updateRun(EditorialRun run) async {
    await AppLog.trace(Layers.db, 'EditorialRepository.updateRun', () async {
      final changed = await _db.update(
        'editorial_runs',
        run.toMap(),
        where: 'run_id = ?',
        whereArgs: [run.runId],
      );
      if (changed == 0) {
        await _db.insert(
          'editorial_runs',
          run.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }, detail: run.runId);
  }

  Future<EditorialRun?> getRun(String runId) async {
    final rows = await _db.query(
      'editorial_runs',
      where: 'run_id = ?',
      whereArgs: [runId],
      limit: 1,
    );
    return rows.isEmpty ? null : EditorialRun.fromMap(rows.first);
  }

  Future<List<EditorialRun>> listRuns({
    String? subscriptionId,
    int limit = 30,
  }) async {
    final rows = await _db.query(
      'editorial_runs',
      where: subscriptionId == null ? null : 'subscription_id = ?',
      whereArgs: subscriptionId == null ? null : [subscriptionId],
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return rows.map(EditorialRun.fromMap).toList();
  }

  Future<void> attachReport(String runId, int reportId) async {
    await _db.update(
      'editorial_runs',
      {'report_id': reportId},
      where: 'run_id = ?',
      whereArgs: [runId],
    );
  }

  /// 供运行记录界面展示：某次运行涉及的原始文章 ID 列表已保存在 item_trace。
  static List<String> tracedArticleIds(EditorialRun run) {
    final ids = <String>{};
    for (final item in run.itemTrace) {
      final raw = item['article_ids'];
      if (raw is List) {
        for (final id in raw) {
          final s = id?.toString();
          if (s != null && s.isNotEmpty) ids.add(s);
        }
      }
    }
    return ids.toList();
  }

  /// 调试/导出用：将运行记录序列化为可读 JSON。
  static String traceJson(EditorialRun run) =>
      const JsonEncoder.withIndent('  ').convert(run.itemTrace);
}
