/// 离线校验 `db/migrations.sql` 与运行时迁移事实源的一致性（P9.2）
///
/// 用法：
///   dart run tool/verify_db_mirror.dart            # 校验镜像，失败返回退出码 1
///   dart run tool/verify_db_mirror.dart --checksums # 打印各版本规范化指纹
///   dart run tool/verify_db_mirror.dart --summary   # 打印版本/语句统计
library;

import 'dart:io';

import 'package:daily_news/services/db_migrations.dart';
import 'package:daily_news/services/db_migration_mirror.dart';

void main(List<String> args) {
  final mirrorFile = File(kMigrationSqlMirrorPath);
  if (!mirrorFile.existsSync()) {
    stderr.writeln('缺少迁移镜像文件: $kMigrationSqlMirrorPath');
    exitCode = 1;
    return;
  }

  if (args.contains('--checksums')) {
    for (final version in kMigrations.keys.toList()..sort()) {
      final checksum = migrationVersionChecksum(kMigrations[version]!);
      stdout.writeln('v$version: $checksum  (${kMigrations[version]!.length} 条语句)');
    }
    return;
  }

  final text = mirrorFile.readAsStringSync();
  if (args.contains('--summary')) {
    final parsed = parseMigrationMirror(text);
    stdout.writeln('镜像版本: v1 → v$kMigrationMirrorVersion');
    stdout.writeln('运行时版本数: ${kMigrations.length}, 镜像版本数: ${parsed.versions.length}');
    final total = kMigrations.values.fold<int>(0, (sum, list) => sum + list.length);
    stdout.writeln('迁移语句总数: $total');
  }

  final diff = diffMigrationMirror(text);
  if (!diff.isEmpty) {
    stderr.writeln(formatMigrationMirrorDiff(diff));
    exitCode = 1;
    return;
  }

  final frozenMismatch = <int>[];
  for (final version in kFrozenMigrationVersions) {
    final expected = kFrozenMigrationChecksums[version];
    final actual = migrationVersionChecksum(kMigrations[version] ?? const <String>[]);
    if (expected != actual) frozenMismatch.add(version);
  }
  if (frozenMismatch.isNotEmpty) {
    stderr.writeln('历史迁移被改写（禁止）: v${frozenMismatch.join(", v")}');
    exitCode = 1;
    return;
  }

  stdout.writeln('OK: $kMigrationSqlMirrorPath 与运行时迁移 v1–v$kDbVersion 逐版本逐语句一致，历史迁移未改写。');
}
