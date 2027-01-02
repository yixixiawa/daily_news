import 'package:flutter/material.dart';

import '../../core/app_style.dart';
import '../../models/news_item.dart';
import '../../models/user_keyword.dart';
import '../../screens/keyword_management_screen.dart';

/// 「我的订阅」横向关键词卡片条（对齐设计稿）
///
/// 数据完全来自真实的用户关注关键词 [keywords]；角标数字统计今日条目中
/// 命中该关键词的条数，不虚构订阅数量或阅读量。
class SubscriptionStrip extends StatelessWidget {
  const SubscriptionStrip({
    super.key,
    required this.keywords,
    required this.items,
  });

  final List<UserKeyword> keywords;
  final List<NewsItem> items;

  /// 统计今日条目中命中某关键词的数量（标题/摘要/正文任一包含）
  static int hitCount(List<NewsItem> items, String keyword) {
    if (keyword.isEmpty) return 0;
    var count = 0;
    for (final item in items) {
      if (item.title.contains(keyword) ||
          item.summary.contains(keyword) ||
          item.body.contains(keyword)) {
        count++;
      }
    }
    return count;
  }

  void _openManage(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const KeywordManagementScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 10, 0, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppStyle.pagePadding,
            ),
            child: Row(
              children: [
                Container(
                  width: 3,
                  height: 16,
                  decoration: BoxDecoration(
                    color: AppStyle.brand,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '我的订阅',
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => _openManage(context),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  child: Text(
                    '管理 ›',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 92,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(
                horizontal: AppStyle.pagePadding,
              ),
              itemCount: keywords.length + (keywords.isEmpty ? 0 : 1),
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                if (index == keywords.length) {
                  return _MoreCard(
                    onTap: () => _openManage(context),
                  );
                }
                final kw = keywords[index];
                final color = AppStyle.accentColor(kw.keyword);
                final icon = AppStyle.accentIcon(kw.keyword);
                final hits = hitCount(items, kw.keyword);
                return Tooltip(
                  message: '${kw.keyword} · 今日命中 $hits 条',
                  child: Semantics(
                    label: '${kw.keyword}，今日命中 $hits 条',
                    child: InkWell(
                      onTap: () => _openManage(context),
                      borderRadius: BorderRadius.circular(AppStyle.cardRadius),
                      child: Container(
                        width: 68,
                        decoration: BoxDecoration(
                          color: color,
                          borderRadius: BorderRadius.circular(
                            AppStyle.cardRadius,
                          ),
                        ),
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(icon, color: Colors.white, size: 22),
                                const SizedBox(height: 6),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  child: Text(
                                    kw.keyword,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (hits > 0)
                              Positioned(
                                right: 6,
                                top: 6,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.28),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    '$hits',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: Colors.white,
                                      fontSize: 10,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          if (keywords.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppStyle.pagePadding,
              ),
              child: Text(
                '还没有关注关键词，点击「管理」添加你感兴趣的领域',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _MoreCard extends StatelessWidget {
  const _MoreCard({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppStyle.cardRadius),
      child: Container(
        width: 68,
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppStyle.cardRadius),
          border: Border.all(
            color: theme.colorScheme.outlineVariant,
            width: 1,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.add, color: theme.colorScheme.primary, size: 22),
            const SizedBox(height: 6),
            Text(
              '更多',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
