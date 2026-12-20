import 'package:flutter/material.dart';

import '../models/user_feedback.dart';

/// 用户反馈按钮组：👍/👎 与 更多/更少
///
/// 点击后针对某个关键词写入反馈并动态调整权重：
/// like +1 / dislike -1 / more +2 / less -2
class FeedbackButtons extends StatelessWidget {
  const FeedbackButtons({
    super.key,
    required this.keywords,
    required this.onFeedback,
  });

  final List<String> keywords;
  final void Function(String keyword, FeedbackType type) onFeedback;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (keywords.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('这条内容对你有帮助吗？',
            style: theme.textTheme.labelMedium
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final kw in keywords) ...[
              ActionChip(
                avatar: const Icon(Icons.thumb_up_outlined, size: 16),
                label: Text(kw),
                tooltip: '想看更多「$kw」相关内容',
                onPressed: () => onFeedback(kw, FeedbackType.more),
              ),
              ActionChip(
                avatar: const Icon(Icons.thumb_down_outlined, size: 16),
                label: Text('少一点$kw'),
                tooltip: '减少「$kw」相关内容',
                onPressed: () => onFeedback(kw, FeedbackType.less),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
