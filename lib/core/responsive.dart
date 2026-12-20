import 'package:flutter/widgets.dart';

/// 响应式布局工具
///
/// 本项目只做移动端，这里的"大屏"指的是 **iPad 横屏 / Android 平板 / 折叠屏展开态**，
/// 不是桌面窗口 —— 不要对桌面端尺寸做额外假设。
class Responsive {
  Responsive._();

  /// 大屏阈值：宽度 ≥ 此值时启用双栏 / 限宽布局
  static const double wideBreakpoint = 720;

  /// 大屏下把内容限制到 760 像素并居中，避免长行阅读疲劳；
  /// 窄屏下保持原始宽度不变。
  ///
  /// 需要"双栏 vs 单栏"分歧较大的页面（首页、新闻详情页）不用本方法，
  /// 而是直接 `LayoutBuilder` + 本常量内联判断，因为左右两栏结构差异大，
  /// 硬套通用容器反而更绕。
  static Widget maxWidth(BuildContext context, {required Widget child}) {
    return LayoutBuilder(builder: (context, constraints) {
      final maxW =
          constraints.maxWidth >= wideBreakpoint ? 760.0 : constraints.maxWidth;
      return Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxW),
          child: child,
        ),
      );
    });
  }
}
