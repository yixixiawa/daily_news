import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../models/category/news_category.dart';
import '../models/raw_article.dart';
import '../services/database_service.dart';
import '../services/editorial/news_classifier.dart';
import '../services/repositories/category_repository.dart';

/// 分类页面与新闻筛选的页面状态（§4.4）。
class CategoryState extends ChangeNotifier {
  CategoryState({CategoryRepository? repository, this.classifier})
      : _injectedRepository = repository;

  final CategoryRepository? _injectedRepository;
  final NewsClassifier? classifier;
  Future<Database>? _databaseFuture;

  Future<CategoryRepository> get _repo async =>
      _injectedRepository ??
      CategoryRepository(
        await (_databaseFuture ??= DatabaseService.instance.database),
      );

  List<CategoryNode> _tree = [];
  List<NewsCategory> _categories = [];
  String? _selectedCategoryId;
  bool _includeChildren = true;
  bool _loading = false;
  Object? _error;
  List<RawArticleWithSources> _articles = [];
  int _articleCount = 0;
  final Map<String, int> _counts = {};

  List<CategoryNode> get tree => List.unmodifiable(_tree);
  List<NewsCategory> get categories => List.unmodifiable(_categories);
  String? get selectedCategoryId => _selectedCategoryId;
  bool get includeChildren => _includeChildren;
  bool get loading => _loading;
  Object? get error => _error;
  List<RawArticleWithSources> get articles => List.unmodifiable(_articles);
  int get articleCount => _articleCount;
  Map<String, int> get counts => Map.unmodifiable(_counts);

  Future<void> load({bool includeInactive = false}) async {
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final repo = await _repo;
      _categories = await repo.getAll(includeInactive: includeInactive);
      _tree = repo.buildTree(_categories);
      final counts = <String, int>{};
      for (final c in _categories) {
        counts[c.categoryId] = await repo.countArticles(
          c.categoryId,
          includeChildren: true,
        );
      }
      _counts
        ..clear()
        ..addAll(counts);
      if (_selectedCategoryId != null &&
          !_categories.any((c) => c.categoryId == _selectedCategoryId)) {
        _selectedCategoryId = null;
      }
    } catch (e) {
      _error = e;
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> selectCategory(String? categoryId, {int limit = 20}) async {
    _selectedCategoryId = categoryId;
    notifyListeners();
    await loadArticlesPage(limit: limit, offset: 0);
  }

  void setIncludeChildren(bool value) {
    _includeChildren = value;
    notifyListeners();
    if (_selectedCategoryId != null) selectCategory(_selectedCategoryId);
  }

  Future<void> loadArticlesPage({
    int limit = 20,
    int offset = 0,
  }) async {
    final id = _selectedCategoryId;
    if (id == null) {
      _articles = const [];
      _articleCount = 0;
      notifyListeners();
      return;
    }
    try {
      final repo = await _repo;
      _articleCount = await repo.countArticles(
        id,
        includeChildren: _includeChildren,
      );
      _articles = await repo.queryArticlesByCategory(
        id,
        includeChildren: _includeChildren,
        limit: limit,
        offset: offset,
      );
    } catch (e) {
      _error = e;
    }
    notifyListeners();
  }

  Future<NewsCategory> createCategory({
    required String name,
    required String slug,
    String? parentId,
    String description = '',
  }) async {
    final created = await (await _repo).createUserCategory(
      name: name,
      slug: slug,
      parentId: parentId,
      description: description,
    );
    await load();
    return created;
  }

  Future<void> updateCategory(NewsCategory category) async {
    await (await _repo).updateCategory(category);
    await load();
  }

  Future<void> setActive(String categoryId, bool active) async {
    await (await _repo).setActive(categoryId, active);
    if (!active && _selectedCategoryId == categoryId) {
      _selectedCategoryId = null;
    }
    await load();
  }

  Future<List<String>> manualCategoriesOf(String articleId) async =>
      (await _repo).getManualCategoryIds(articleId);

  /// 用户手动调整文章分类（带手动锁）。
  Future<void> setManualCategories(
    String articleId,
    List<String> categoryIds,
  ) async {
    await (await _repo).setManualCategories(articleId, categoryIds);
    await load();
    if (_selectedCategoryId != null) {
      await loadArticlesPage();
    }
  }
}
