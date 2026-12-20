/// 本地存储占用概况（设置页「存储与清理」展示用）
class StorageStats {
  /// 已保存的日报条数
  final int reports;

  /// 用户反馈条数
  final int feedback;

  /// 质量评分条数
  final int ratings;

  /// 生成缓存条数
  final int cache;

  /// SQLite 数据库文件估算占用（字节）
  final int bytes;

  const StorageStats({
    this.reports = 0,
    this.feedback = 0,
    this.ratings = 0,
    this.cache = 0,
    this.bytes = 0,
  });

  /// 人类可读的占用文案（< 1MB 用 KB，否则用 MB）
  String get sizeText {
    if (bytes <= 0) return '0 KB';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}
