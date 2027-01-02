import 'package:flutter/material.dart';

/// 首页视觉设计 token（对齐 UI 设计稿，纯色方案）
///
/// 只放纯常量与无副作用的选择函数，不依赖 BuildContext 或业务状态，
/// 供 widgets/home 与 screens/home_screen 共用，避免各处硬编码颜色。
class AppStyle {
  AppStyle._();

  /// 品牌蓝（与应用主题 seed 一致）
  static const Color brand = Color(0xFF4F6AF6);
  static const Color brandDeep = Color(0xFF3D55D8);

  /// Hero Banner 纯色背景（浅色 / 深色各一档，保证白色文字对比度）
  static const Color bannerLight = Color(0xFF5B7DE8);
  static const Color bannerDark = Color(0xFF2C3E78);

  /// 普通卡片圆角与页面边距
  static const double cardRadius = 16;
  static const double heroRadius = 20;
  static const double tileRadius = 12;
  static const double pagePadding = 16;

  /// 订阅 / 分类卡片色板（按 key 稳定映射，保证同一关键词颜色不变）
  static const List<Color> accents = [
    Color(0xFF4F6AF6), // 蓝
    Color(0xFFFF9F43), // 橙
    Color(0xFF7C6CF6), // 紫
    Color(0xFF2ED573), // 绿
    Color(0xFF1ABC9C), // 青
    Color(0xFFE86FA0), // 粉
    Color(0xFFE05A5A), // 红
    Color(0xFF3AA7F0), // 天蓝
  ];

  static const List<IconData> icons = [
    Icons.science_outlined,
    Icons.account_balance_wallet_outlined,
    Icons.devices_other_outlined,
    Icons.sports_esports_outlined,
    Icons.sports_soccer_outlined,
    Icons.animation_outlined,
    Icons.public_outlined,
    Icons.article_outlined,
  ];

  /// 按字符串稳定取色板下标（不依赖 Random，避免每次重建换色）
  static int hashOf(String key) {
    var h = 0;
    for (final code in key.codeUnits) {
      h = (h * 31 + code) & 0x7fffffff;
    }
    return h;
  }

  static Color accentColor(String key) =>
      accents[hashOf(key) % accents.length];

  static IconData accentIcon(String key) =>
      icons[hashOf(key) % icons.length];

  /// 根据分类名给出更贴切的图标；未命中时回退到稳定哈希图标
  static IconData categoryIcon(String category) {
    final c = category.toLowerCase();
    if (c.contains('科技') || c.contains('互联网') || c.contains('技术')) {
      return Icons.computer_outlined;
    }
    if (c.contains('财经') || c.contains('商业') || c.contains('经济')) {
      return Icons.trending_up_outlined;
    }
    if (c.contains('数码') || c.contains('硬件') || c.contains('手机')) {
      return Icons.devices_other_outlined;
    }
    if (c.contains('游戏') || c.contains('电竞')) {
      return Icons.sports_esports_outlined;
    }
    if (c.contains('体育') || c.contains('运动')) {
      return Icons.sports_soccer_outlined;
    }
    if (c.contains('动漫') || c.contains('二次元')) {
      return Icons.animation_outlined;
    }
    if (c.contains('安全') || c.contains('漏洞')) {
      return Icons.shield_outlined;
    }
    if (c.contains('国际') || c.contains('政策') || c.contains('世界')) {
      return Icons.public_outlined;
    }
    return accentIcon(category);
  }
}
