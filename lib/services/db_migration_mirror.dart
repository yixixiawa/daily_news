/// 数据库迁移 SQL 镜像校验器（P9.2）
///
/// 职责边界：
/// - [db_migrations.dart] 中的 [kMigrations] 是运行时迁移的**唯一事实源**；
/// - `db/migrations.sql` 仅是可审阅的镜像，必须逐版本逐语句与事实源一致；
/// - 本文件为纯 Dart，不依赖 Flutter 绑定，可用于 `flutter test` 与离线工具。
///
/// 镜像文件格式约定：
/// ```sql
/// -- @MIGRATION_VERSION 1
/// CREATE TABLE ...;
/// -- @END_MIGRATION_VERSION
/// ```
/// 版本块内只允许出现该版本在 [kMigrations] 中声明的语句；
/// 非迁移的参考说明（FTS5、清理策略等）必须整段注释并放在版本块之外。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'db_migrations.dart';

export 'db_migrations.dart' show kMigrationSqlMirrorPath, kMigrationMirrorVersion;

/// 版本块起始标记：`-- @MIGRATION_VERSION <n>`
const String kMigrationVersionBeginMarker = '-- @MIGRATION_VERSION';

/// 版本块结束标记：`-- @END_MIGRATION_VERSION`
const String kMigrationVersionEndMarker = '-- @END_MIGRATION_VERSION';

/// 冻结的历史迁移版本（v1–v10）：这些版本已随历史版本发布，禁止回改。
const List<int> kFrozenMigrationVersions = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];

/// 已发布历史迁移的 SHA-256 指纹（覆盖规范化后的语句序列，按版本顺序拼接）。
///
/// 用于防止有人"顺手"改写历史迁移；任何历史语句变更都会导致校验失败。
const Map<int, String> kFrozenMigrationChecksums = <int, String>{
  1: 'b8b950bfbff9ad5f8461910791dd205ff1a2dc1d02b71b50e5283d2fd6d00e1b',
  2: 'e97c7af35372a3fd6eab9e99d8e0f2fd7b6d7e81fbc2346adb00bbf8c89d6f7b',
  3: 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
  4: 'a9b0cc0c3686b3b45d67f01dba97a14cb87e465995fecb384ace80725b058ef3',
  5: 'a1f092bb19a9b1a30f536fa227c9c2e17b9d7c937cb3d90583af958eaf0aa1e3',
  6: 'ad5ab9a9f45f61920b3a1c820e1393a5af8d7a3cbcf559f13d0115a4985f4a95',
  7: 'be464ebf99cfb7c96f719f779680e851d07176ae4690ab420a083b500461cffd',
  8: '25af65415f69f778226f8da66f1aaa949d470bb50e8cabce543f21a35eef3d74',
  9: '0083da3cbefa0bf0cdf6202978efd55326780638d75721899478a00480aeb94b',
  10: 'f8c7e647c1b69ec21aaf04742563a83311cef05c9a4eff5b540783c3a1777b4c',
};

/// 计算单个迁移版本的规范化内容指纹（SHA-256 hex）。
String migrationVersionChecksum(Iterable<String> statements) {
  final payload = statements.map(normalizeSqlStatement).join('\n');
  return sha256.convert(utf8.encode(payload)).toString();
}

/// 镜像解析结果
class MigrationMirrorParseResult {
  const MigrationMirrorParseResult({
    required this.versions,
    required this.outsideStatements,
  });

  /// 版本 → 规范化之后的 SQL 语句列表（顺序与运行时一致）
  final Map<int, List<String>> versions;

  /// 版本块之外的可执行语句；正常镜像应为空
  final List<String> outsideStatements;
}

/// 单条迁移语句差异
class MigrationStatementDiff {
  const MigrationStatementDiff({
    required this.version,
    required this.index,
    required this.runtime,
    required this.mirror,
  });

  final int version;
  final int index;
  final String? runtime;
  final String? mirror;

  @override
  String toString() {
    final r = runtime == null ? '<缺失>' : runtime!;
    final m = mirror == null ? '<缺失>' : mirror!;
    return 'v$version 第 ${index + 1} 条\n'
        '  运行时: $r\n'
        '  镜像:   $m';
  }
}

/// 镜像与运行时迁移的完整差异报告
class MigrationMirrorDiff {
  const MigrationMirrorDiff({
    required this.missingVersions,
    required this.extraVersions,
    required this.statementDiffs,
    required this.outsideStatements,
    required this.versionMismatch,
  });

  /// 运行时存在但镜像缺失的版本
  final List<int> missingVersions;

  /// 镜像存在但运行时不存在的版本
  final List<int> extraVersions;

  /// 同版本内逐条语句差异
  final List<MigrationStatementDiff> statementDiffs;

  /// 版本块之外的可执行语句（应为 0 条）
  final List<String> outsideStatements;

  /// 镜像最高版本与 [kDbVersion] 不一致时的说明
  final String? versionMismatch;

  bool get isEmpty =>
      missingVersions.isEmpty &&
      extraVersions.isEmpty &&
      statementDiffs.isEmpty &&
      outsideStatements.isEmpty &&
      versionMismatch == null;
}

/// 规范化单条 SQL 语句：去除注释、首尾分号与多余空白。
///
/// 保留字符串字面量内容与大小写；仅消除排版差异，因此缩进/换行变化
/// 不会造成误报，而任何 SQL 语义变化都会被检出。
String normalizeSqlStatement(String raw) {
  var s = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  s = s.replaceAll(RegExp(r'--[^\n]*'), ' ');
  s = s.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), ' ');
  s = s.trim();
  while (s.endsWith(';')) {
    s = s.substring(0, s.length - 1).trimRight();
  }
  return s.replaceAll(RegExp(r'\s+'), ' ');
}

/// 将 SQL 文本按分号切为规范化语句列表，感知单引号字符串与 `''` 转义。
List<String> splitSqlStatements(String sqlText) {
  final statements = <String>[];
  final buf = StringBuffer();
  var inQuote = false;
  for (var i = 0; i < sqlText.length; i++) {
    final ch = sqlText[i];
    if (ch == "'") {
      if (inQuote && i + 1 < sqlText.length && sqlText[i + 1] == "'") {
        buf.write("''");
        i++;
        continue;
      }
      inQuote = !inQuote;
      buf.write(ch);
      continue;
    }
    if (ch == ';' && !inQuote) {
      final normalized = normalizeSqlStatement(buf.toString());
      if (normalized.isNotEmpty) statements.add(normalized);
      buf.clear();
      continue;
    }
    buf.write(ch);
  }
  if (inQuote) {
    throw const FormatException('SQL 镜像中存在未闭合的单引号');
  }
  final tail = normalizeSqlStatement(buf.toString());
  if (tail.isNotEmpty) statements.add(tail);
  return statements;
}

final RegExp _beginPattern = RegExp(r'^--\s*@MIGRATION_VERSION\s+(\d+)\s*$');
final RegExp _endPattern = RegExp(r'^--\s*@END_MIGRATION_VERSION\s*$');

/// 解析镜像文本，严格校验版本标记结构。
MigrationMirrorParseResult parseMigrationMirror(String text) {
  final versions = <int, List<String>>{};
  final outside = StringBuffer();
  final block = StringBuffer();
  int? current;

  for (final line in text.replaceAll('\r\n', '\n').split('\n')) {
    final trimmed = line.trim();
    final begin = _beginPattern.firstMatch(trimmed);
    final end = _endPattern.firstMatch(trimmed);
    if (begin != null) {
      if (current != null) {
        throw FormatException('v$current 的结束标记缺失前又出现新版本标记');
      }
      final version = int.parse(begin.group(1)!);
      if (versions.containsKey(version)) {
        throw FormatException('重复的版本块 v$version');
      }
      current = version;
      block.clear();
      continue;
    }
    if (end != null) {
      if (current == null) {
        throw const FormatException('出现无匹配起始标记的结束标记');
      }
      versions[current] = splitSqlStatements(block.toString());
      current = null;
      block.clear();
      continue;
    }
    if (current != null) {
      block.writeln(line);
    } else {
      outside.writeln(line);
    }
  }
  if (current != null) {
    throw FormatException('v$current 缺少结束标记 $_endPattern');
  }
  return MigrationMirrorParseResult(
    versions: versions,
    outsideStatements: splitSqlStatements(outside.toString()),
  );
}

/// 比对镜像与运行时迁移，返回逐版本、逐语句的差异。
MigrationMirrorDiff diffMigrationMirror(
  String mirrorText, {
  Map<int, List<String>> runtime = kMigrations,
  int expectedVersion = kMigrationMirrorVersion,
}) {
  final parsed = parseMigrationMirror(mirrorText);
  final missing = <int>[];
  final extra = <int>[];
  final diffs = <MigrationStatementDiff>[];

  for (final v in runtime.keys) {
    if (!parsed.versions.containsKey(v)) {
      missing.add(v);
      continue;
    }
    final expected = runtime[v]!.map(normalizeSqlStatement).toList();
    final actual = parsed.versions[v]!;
    final length = expected.length > actual.length ? expected.length : actual.length;
    for (var i = 0; i < length; i++) {
      final e = i < expected.length ? expected[i] : null;
      final a = i < actual.length ? actual[i] : null;
      if (e != a) {
        diffs.add(MigrationStatementDiff(
          version: v,
          index: i,
          runtime: e,
          mirror: a,
        ));
      }
    }
  }
  for (final v in parsed.versions.keys) {
    if (!runtime.containsKey(v)) extra.add(v);
  }
  missing.sort();
  extra.sort();

  final declaredMax = parsed.versions.keys.isEmpty ? 0 : parsed.versions.keys.reduce((a, b) => a > b ? a : b);
  String? mismatch;
  if (declaredMax != expectedVersion) {
    mismatch = '镜像最高版本为 v$declaredMax，期望 v$expectedVersion';
  }

  return MigrationMirrorDiff(
    missingVersions: missing,
    extraVersions: extra,
    statementDiffs: diffs,
    outsideStatements: parsed.outsideStatements,
    versionMismatch: mismatch,
  );
}

/// 将差异报告格式化为可读文本，便于测试失败时定位。
String formatMigrationMirrorDiff(MigrationMirrorDiff diff) {
  if (diff.isEmpty) return '迁移镜像一致';
  final parts = <String>[];
  if (diff.versionMismatch != null) parts.add(diff.versionMismatch!);
  if (diff.missingVersions.isNotEmpty) {
    parts.add('镜像缺失版本: ${diff.missingVersions.join(", ")}');
  }
  if (diff.extraVersions.isNotEmpty) {
    parts.add('镜像多余版本: ${diff.extraVersions.join(", ")}');
  }
  if (diff.outsideStatements.isNotEmpty) {
    parts.add('版本块之外存在 ${diff.outsideStatements.length} 条可执行语句:');
    for (final s in diff.outsideStatements) {
      parts.add('  $s');
    }
  }
  for (final d in diff.statementDiffs) {
    parts.add(d.toString());
  }
  return parts.join('\n');
}
