import 'package:flutter/material.dart';

import '../../core/app_style.dart';

/// 首页顶部纯色 Hero Banner（对齐设计稿，暂不使用插画背景）
///
/// 两页可滑动文案 + 底部页码指示点；背景使用 [AppStyle.bannerLight] /
/// [AppStyle.bannerDark] 纯色，文字为高对比度白色。
class HeroBanner extends StatefulWidget {
  const HeroBanner({super.key});

  @override
  State<HeroBanner> createState() => _HeroBannerState();
}

class _HeroBannerState extends State<HeroBanner> {
  final PageController _controller = PageController();
  int _page = 0;

  static const _slides = [
    (
      title: '在信息的海洋中\n找到你关心的世界',
      subtitle: '基于本地数据库，为你呈现每日精选资讯',
    ),
    (
      title: '每日精选\n按需生成',
      subtitle: '本地缓存秒出 · 支持离线回顾',
    ),
  ];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bg =
        theme.brightness == Brightness.dark ? AppStyle.bannerDark : AppStyle.bannerLight;
    final isWide = MediaQuery.sizeOf(context).width >= 720;

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppStyle.pagePadding,
        8,
        AppStyle.pagePadding,
        4,
      ),
      child: Container(
        height: isWide ? 196 : 176,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppStyle.heroRadius),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            PageView.builder(
              controller: _controller,
              itemCount: _slides.length,
              onPageChanged: (i) => setState(() => _page = i),
              itemBuilder: (_, i) {
                final slide = _slides[i];
                return Padding(
                  padding: const EdgeInsets.fromLTRB(22, 24, 22, 34),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        slide.title,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          height: 1.35,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        slide.subtitle,
                        maxLines: 2,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: Colors.white.withValues(alpha: 0.86),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            Positioned(
              left: 22,
              bottom: 14,
              child: Row(
                children: [
                  for (var i = 0; i < _slides.length; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      width: _page == i ? 14 : 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(
                          alpha: _page == i ? 0.95 : 0.45,
                        ),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
