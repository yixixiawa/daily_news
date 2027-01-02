/// 订阅升级过滤条件（§7.2 D）：分类、关键词、实体/项目/事件、质量阈值与时间范围。
class SubscriptionFilters {
  const SubscriptionFilters({
    this.categoryIds = const [],
    this.entities = const [],
    this.keywords = const [],
    this.events = const [],
    this.minQualityScore = 0,
    this.sinceHours = 0,
    this.maxPushPerDay = 20,
  });

  static const hardMaxPushPerDay = 100;
  static const hardMaxSinceHours = 24 * 30;

  final List<String> categoryIds;
  final List<(String value, String type)> entities;
  final List<String> keywords;
  final List<String> events;
  final double minQualityScore;
  final int sinceHours;
  final int maxPushPerDay;

  SubscriptionFilters copyWith({
    List<String>? categoryIds,
    List<(String value, String type)>? entities,
    List<String>? keywords,
    List<String>? events,
    double? minQualityScore,
    int? sinceHours,
    int? maxPushPerDay,
  }) =>
      SubscriptionFilters(
        categoryIds: categoryIds ?? this.categoryIds,
        entities: entities ?? this.entities,
        keywords: keywords ?? this.keywords,
        events: events ?? this.events,
        minQualityScore: minQualityScore ?? this.minQualityScore,
        sinceHours: sinceHours ?? this.sinceHours,
        maxPushPerDay: maxPushPerDay ?? this.maxPushPerDay,
      );

  /// 多条件之间取并集（关键词/实体/事件/分类任一命中即可），
  /// 并统一施加质量阈值与时间范围两个硬过滤。
  bool matches({
    required DateTime now,
    DateTime? publishedAt,
    double qualityScore = 0,
    List<String> categoryIds = const [],
    String title = '',
    String content = '',
  }) {
    if (qualityScore < minQualityScore) return false;
    if (sinceHours > 0 && publishedAt != null) {
      if (now.toUtc().difference(publishedAt.toUtc()).inHours > sinceHours) {
        return false;
      }
    }
    final hasTarget = this.categoryIds.isNotEmpty ||
        keywords.isNotEmpty ||
        events.isNotEmpty ||
        entities.isNotEmpty;
    if (!hasTarget) return true;

    final categorySet = this.categoryIds.toSet();
    if (categoryIds.any(categorySet.contains)) return true;
    final haystack = '$title $content';
    for (final keyword in keywords) {
      if (keyword.isNotEmpty && haystack.contains(keyword)) return true;
    }
    for (final event in events) {
      if (event.isNotEmpty && haystack.contains(event)) return true;
    }
    for (final entity in entities) {
      if (entity.$1.isNotEmpty && haystack.contains(entity.$1)) return true;
    }
    return false;
  }
}
