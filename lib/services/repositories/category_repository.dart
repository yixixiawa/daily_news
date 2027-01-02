import 'package:sqflite/sqflite.dart';

import '../../core/log.dart';
import '../../models/category/news_category.dart';
import '../../models/raw_article.dart';
import 'article_repository.dart';

/// 分类 Repository：分类树、层级查询、文章多标签关联与手动锁（§4.4–§4.6）。
///
/// 约束：
/// - 系统内置分类以稳定 slug / ID 幂等 upsert，不重复创建；
/// - 系统分类不可物理删除，只能停用；
/// - 删除父分类前必须处理子分类，禁止级联删除文章分类关联；
/// - 手动分类不得被自动分类任务覆盖；
/// - 不存在或已停用的分类不会写入关联表。
class CategoryRepository {
  CategoryRepository(this._db);

  final Database _db;
  static const String classifierVersion = 'rule_v1';

  /// 幂等写入内置分类（重复启动不会重复插入，也不覆盖用户改名/停用）。
  Future<void> ensureBuiltins() async {
    await AppLog.trace(Layers.db, 'CategoryRepository.ensureBuiltins', () async {
      await _db.transaction((txn) async {
        for (final c in NewsCategory.builtins()) {
          await txn.insert(
            'news_categories',
            c.toMap(),
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
      });
    });
  }

  Future<List<NewsCategory>> getAll({bool includeInactive = false}) async {
    await ensureBuiltins();
    final rows = await _db.query(
      'news_categories',
      where: includeInactive ? null : 'is_active = 1',
      orderBy: 'sort_order ASC, name ASC',
    );
    return rows.map(NewsCategory.fromMap).toList();
  }

  Future<NewsCategory?> getById(String categoryId) async {
    final rows = await _db.query(
      'news_categories',
      where: 'category_id = ?',
      whereArgs: [categoryId],
      limit: 1,
    );
    return rows.isEmpty ? null : NewsCategory.fromMap(rows.first);
  }

  Future<NewsCategory?> getBySlug(String slug) async {
    final rows = await _db.query(
      'news_categories',
      where: 'slug = ?',
      whereArgs: [slug],
      limit: 1,
    );
    return rows.isEmpty ? null : NewsCategory.fromMap(rows.first);
  }

  /// 返回按父子层级组织的分类树（仅包含启用分类）。
  List<CategoryNode> buildTree(List<NewsCategory> categories) {
    final children = <String?, List<NewsCategory>>{};
    for (final c in categories) {
      children.putIfAbsent(c.parentId, () => []).add(c);
    }
    List<CategoryNode> expand(String? parent) => [
      for (final c in children[parent] ?? const <NewsCategory>[])
        CategoryNode(category: c, children: expand(c.categoryId)),
    ];
    return expand(null);
  }

  Future<NewsCategory> createUserCategory({
    required String name,
    required String slug,
    String? parentId,
    String description = '',
    int sortOrder = 0,
  }) async {
    final cleanSlug = slug.trim().toLowerCase();
    if (!RegExp(r'^[a-z0-9][a-z0-9_.-]*$').hasMatch(cleanSlug)) {
      throw ArgumentError('分类 slug 格式不合法：$slug');
    }
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('分类名称不能为空');
    await ensureBuiltins();
    final id = 'cat_${cleanSlug.replaceAll('.', '_')}';
    if (await getById(id) != null || await getBySlug(cleanSlug) != null) {
      throw StateError('分类 ID 或 slug 已存在：$cleanSlug');
    }
    if (parentId != null) {
      final parent = await getById(parentId);
      if (parent == null || !parent.isActive) {
        throw StateError('父分类不存在或已停用');
      }
      if (parentId == id) throw ArgumentError('父分类不能指向自身');
    }
    final now = DateTime.now().toUtc();
    final category = NewsCategory(
      categoryId: id,
      parentId: parentId,
      slug: cleanSlug,
      name: cleanName,
      description: description.trim(),
      origin: CategoryOrigin.user,
      sortOrder: sortOrder,
      createdAt: now,
      updatedAt: now,
    );
    await _db.insert('news_categories', category.toMap());
    return category;
  }

  /// 修改名称/描述/父分类/排序/启停；系统分类只允许改名等普通维护，不允许物理删除。
  Future<void> updateCategory(NewsCategory category) async {
    final existing = await getById(category.categoryId);
    if (existing == null) throw StateError('分类不存在');
    if (category.parentId == category.categoryId) {
      throw ArgumentError('父分类不能指向自身');
    }
    if (category.parentId != null) {
      final parent = await getById(category.parentId!);
      if (parent == null || !parent.isActive) {
        throw StateError('父分类不存在或已停用');
      }
      if (await _isDescendant(parent, category.categoryId)) {
        throw ArgumentError('不能将分类移动到自己的子分类下');
      }
    }
    await _db.update(
      'news_categories',
      {
        'parent_id': category.parentId,
        'name': category.name.trim(),
        'description': category.description.trim(),
        'is_active': category.isActive ? 1 : 0,
        'sort_order': category.sortOrder,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'category_id = ?',
      whereArgs: [category.categoryId],
    );
  }

  Future<void> setActive(String categoryId, bool active) async {
    final existing = await getById(categoryId);
    if (existing == null) throw StateError('分类不存在');
    await _db.update(
      'news_categories',
      {
        'is_active': active ? 1 : 0,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'category_id = ?',
      whereArgs: [categoryId],
    );
  }

  /// 仅用户自定义分类可物理删除；有子分类或文章关联时拒绝，避免破坏引用。
  Future<void> deleteUserCategory(String categoryId) async {
    final existing = await getById(categoryId);
    if (existing == null) return;
    if (existing.origin == CategoryOrigin.system) {
      throw StateError('系统分类不可删除，可将其停用');
    }
    final children = await _db.rawQuery(
      'SELECT 1 FROM news_categories WHERE parent_id = ? LIMIT 1',
      [categoryId],
    );
    if (children.isNotEmpty) {
      throw StateError('请先处理子分类再删除父分类');
    }
    final linked = await _db.rawQuery(
      'SELECT 1 FROM article_categories WHERE category_id = ? LIMIT 1',
      [categoryId],
    );
    if (linked.isNotEmpty) {
      throw StateError('该分类已有文章关联，请先停用或移除关联');
    }
    await _db.delete(
      'news_categories',
      where: 'category_id = ?',
      whereArgs: [categoryId],
    );
  }

  Future<bool> _isDescendant(NewsCategory candidate, String ancestorId) async {
    var current = candidate;
    final seen = <String>{};
    while (current.parentId != null) {
      if (current.parentId == ancestorId) return true;
      if (!seen.add(current.parentId!)) return true; // 防脏数据环
      final parent = await getById(current.parentId!);
      if (parent == null) return false;
      current = parent;
    }
    return false;
  }

  /// 读取一篇文章的全部有效分类关联。
  Future<List<ArticleCategory>> getForArticle(String articleId) async {
    final rows = await _db.rawQuery(
      '''
      SELECT ac.* FROM article_categories ac
      JOIN news_categories c ON c.category_id = ac.category_id
      WHERE ac.article_id = ? AND c.is_active = 1
      ORDER BY ac.is_manual DESC, ac.confidence DESC''',
      [articleId],
    );
    return rows.map(ArticleCategory.fromMap).toList();
  }

  Future<List<String>> getManualCategoryIds(String articleId) async {
    final rows = await _db.query(
      'article_categories',
      columns: ['category_id'],
      where: 'article_id = ? AND is_manual = 1',
      whereArgs: [articleId],
    );
    return [for (final r in rows) r['category_id'] as String];
  }

  /// 自动分类写入：跳过已手动锁定的分类；未知/停用分类直接拒绝（不静默写入）。
  Future<List<ArticleCategory>> applyAutoClassification(
    String articleId,
    List<ArticleCategory> candidates, {
    bool allowOverrideManual = false,
  }) async {
    await ensureBuiltins();
    final manual = allowOverrideManual
        ? const <String>[]
        : await getManualCategoryIds(articleId);
    final activeIds = {
      for (final c in await getAll())
        c.categoryId,
    };
    return _db.transaction((txn) async {
      final written = <ArticleCategory>[];
      for (final candidate in candidates) {
        if (!activeIds.contains(candidate.categoryId)) {
          throw StateError('分类不存在或已停用：${candidate.categoryId}');
        }
        if (!allowOverrideManual) {
          // 手动锁定的文章不允许自动任务新增或修改任何自动关联。
          if (manual.isNotEmpty) continue;
        }
        await txn.insert(
          'article_categories',
          candidate.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        written.add(candidate);
      }
      return written;
    });
  }

  /// 用户手动调整分类：先清掉自动关联与取消的手动关联，再写入手动锁记录。
  /// 不修改原始文章正文（§4.7）。
  Future<void> setManualCategories(
    String articleId,
    List<String> categoryIds,
  ) async {
    await ensureBuiltins();
    final activeIds = {for (final c in await getAll()) c.categoryId};
    for (final id in categoryIds) {
      if (!activeIds.contains(id)) {
        throw StateError('分类不存在或已停用：$id');
      }
    }
    final unique = categoryIds.toSet().toList();
    final now = DateTime.now().toUtc().toIso8601String();
    await _db.transaction((txn) async {
      await txn.delete(
        'article_categories',
        where: 'article_id = ? AND is_manual = 0',
        whereArgs: [articleId],
      );
      final existingManual = await txn.query(
        'article_categories',
        columns: ['category_id'],
        where: 'article_id = ? AND is_manual = 1',
        whereArgs: [articleId],
      );
      for (final row in existingManual) {
        final id = row['category_id'] as String;
        if (!unique.contains(id)) {
          await txn.delete(
            'article_categories',
            where: 'article_id = ? AND category_id = ?',
            whereArgs: [articleId, id],
          );
        }
      }
      for (final id in unique) {
        await txn.insert(
          'article_categories',
          ArticleCategory(
            articleId: articleId,
            categoryId: id,
            classificationSource: ClassificationSource.manual,
            classifierVersion: 'manual',
            isManual: true,
            classifiedAt: DateTime.now().toUtc(),
          ).toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      // 显式触达 classified_at，便于排序与审计
      await txn.rawUpdate(
        'UPDATE article_categories SET classified_at = ? WHERE article_id = ?',
        [now, articleId],
      );
    });
  }

  /// 分类文章数（含子分类时可传 [includeChildren]）。
  Future<int> countArticles(
    String categoryId, {
    bool includeChildren = false,
  }) async {
    final ids = includeChildren ? await _descendantIds(categoryId) : [categoryId];
    if (ids.isEmpty) return 0;
    final marks = List.filled(ids.length, '?').join(',');
    final rows = await _db.rawQuery(
      'SELECT COUNT(DISTINCT article_id) AS c FROM article_categories '
      'WHERE category_id IN ($marks)',
      ids,
    );
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  Future<List<String>> _descendantIds(String rootId) async {
    final all = await getAll();
    final ids = <String>{rootId};
    var changed = true;
    while (changed) {
      changed = false;
      for (final c in all) {
        if (c.parentId != null && ids.contains(c.parentId) && ids.add(c.categoryId)) {
          changed = true;
        }
      }
    }
    return ids.toList();
  }

  /// 按分类分页查询原始文章，避免一次加载全部文章（§4.7）。
  Future<List<RawArticleWithSources>> queryArticlesByCategory(
    String categoryId, {
    bool includeChildren = false,
    int limit = 20,
    int offset = 0,
  }) async {
    final ids = includeChildren ? await _descendantIds(categoryId) : [categoryId];
    if (ids.isEmpty) return const [];
    final marks = List.filled(ids.length, '?').join(',');
    final rows = await _db.rawQuery(
      '''
      SELECT DISTINCT a.* FROM raw_articles a
      JOIN article_categories ac ON ac.article_id = a.article_id
      WHERE ac.category_id IN ($marks)
      ORDER BY a.fetched_at DESC, a.published_at DESC
      LIMIT ? OFFSET ?''',
      [...ids, limit, offset],
    );
    final articlesRepo = ArticleRepository(_db);
    final results = <RawArticleWithSources>[];
    for (final row in rows) {
      final item = await articlesRepo.getById(row['article_id'] as String);
      if (item != null) results.add(item);
    }
    return results;
  }
}

class CategoryNode {
  const CategoryNode({required this.category, this.children = const []});

  final NewsCategory category;
  final List<CategoryNode> children;
}
