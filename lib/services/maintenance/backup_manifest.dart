/// 备份格式规范与恢复校验器（P9.2 §4.5 / §4.6）
///
/// 格式规范（formatVersion = 2）：
/// - `format`: 固定为 `daily_news_backup`
/// - `formatVersion`: 备份格式版本，当前为 2
/// - `schemaVersion`: 导出时的数据库版本（1..kDbVersion）
/// - `appVersion`: 导出时的应用版本
/// - `exportedAt`: UTC ISO-8601 时间
/// - `checksumAlgorithm`: `sha256`
/// - `checksumEncoding`: `hex`（小写十六进制）
/// - `checksumSpec`: 规范化规则说明
/// - `checksum`: SHA-256(UTF-8(canonicalJson({'tables': <按表名排序>})))
/// - `rowCounts`: 每张表的行数
/// - `tables`: 受控表 → 行数组（行内 key 由规范化排序）
///
/// canonicalJson 定义：递归按 key 字典序排序、不输出任何空白、
/// 字符串按 JSON 标准转义；数值保持 JSON 数字表示。
/// checksum 覆盖实际表数据，任何字段增删改都会导致校验失败。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../db_migrations.dart';

/// 备份格式标识
const String kBackupFormat = 'daily_news_backup';

/// 备份格式版本（v1 为无校验和的旧格式，恢复时明确拒绝）
const int kBackupFormatVersion = 2;

/// 校验算法与编码
const String kBackupChecksumAlgorithm = 'sha256';
const String kBackupChecksumEncoding = 'hex';
const String kBackupChecksumSpec =
    'sha256(utf8(canonical_json({"tables": tables}))); '
    'canonical_json = recursive key sort, no whitespace';

/// 应用版本（与 pubspec.yaml 保持一致；用于导入时向用户展示来源版本）
const String kBackupAppVersion = '1.0.0+1';

/// 备份损坏 / 格式不合法
class BackupFormatException implements Exception {
  const BackupFormatException(this.message);

  final String message;

  @override
  String toString() => 'BackupFormatException: $message';
}

/// 备份 checksum 不匹配
class BackupChecksumException implements Exception {
  const BackupChecksumException(this.message);

  final String message;

  @override
  String toString() => 'BackupChecksumException: $message';
}

/// 未知或不兼容的 schemaVersion
class UnsupportedSchemaVersionException implements Exception {
  const UnsupportedSchemaVersionException(this.message);

  final String message;

  @override
  String toString() => 'UnsupportedSchemaVersionException: $message';
}

/// 备份元信息
class BackupManifest {
  const BackupManifest({
    required this.formatVersion,
    required this.schemaVersion,
    required this.appVersion,
    required this.exportedAt,
    required this.checksumAlgorithm,
    required this.checksumEncoding,
    required this.checksum,
    required this.rowCounts,
    required this.tables,
  });

  final int formatVersion;
  final int schemaVersion;
  final String appVersion;
  final String exportedAt;
  final String checksumAlgorithm;
  final String checksumEncoding;
  final String checksum;
  final Map<String, int> rowCounts;
  final List<String> tables;

  Map<String, Object?> toJson() => {
        'format': kBackupFormat,
        'formatVersion': formatVersion,
        'schemaVersion': schemaVersion,
        'appVersion': appVersion,
        'exportedAt': exportedAt,
        'checksumAlgorithm': checksumAlgorithm,
        'checksumEncoding': checksumEncoding,
        'checksumSpec': kBackupChecksumSpec,
        'checksum': checksum,
        'rowCounts': rowCounts,
        'tables': tables,
      };
}

/// 经校验的备份文档
class BackupDocument {
  const BackupDocument({
    required this.manifest,
    required this.tables,
  });

  final BackupManifest manifest;
  final Map<String, List<Map<String, Object?>>> tables;
}

/// 递归按 key 排序、无空白的规范化 JSON 编码。
String canonicalJsonEncode(Object? value) {
  if (value == null) return 'null';
  if (value is Map) {
    final entries = value.entries.toList()
      ..sort((a, b) => a.key.toString().compareTo(b.key.toString()));
    return '{${entries.map((e) => '${jsonEncode(e.key.toString())}:${canonicalJsonEncode(e.value)}').join(',')}}';
  }
  if (value is List) {
    return '[${value.map(canonicalJsonEncode).join(',')}]';
  }
  if (value is String || value is num || value is bool) {
    return jsonEncode(value);
  }
  throw BackupFormatException('不支持的 JSON 值类型: ${value.runtimeType}');
}

/// 构造 checksum 覆盖的规范化数据载荷。
Map<String, Object?> buildBackupPayload(
  Map<String, List<Map<String, Object?>>> tables,
) {
  final sorted = <String, List<Map<String, Object?>>>{};
  final names = tables.keys.toList()..sort();
  for (final name in names) {
    sorted[name] = tables[name]!;
  }
  return {'tables': sorted};
}

/// 计算备份数据内容的 SHA-256 十六进制校验和。
String computeBackupChecksum(Map<String, List<Map<String, Object?>>> tables) {
  final payload = canonicalJsonEncode(buildBackupPayload(tables));
  return sha256.convert(utf8.encode(payload)).toString();
}

/// 恢复前校验备份完整性、格式、版本、checksum 与表结构。
///
/// 任何异常均为 [BackupFormatException] / [BackupChecksumException] /
/// [UnsupportedSchemaVersionException]，调用方无需捕获泛化异常。
BackupDocument validateBackup(
  String raw, {
  Map<String, List<String>>? currentColumns,
  Set<String>? allowedTables,
}) {
  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException catch (e) {
    throw BackupFormatException('备份 JSON 损坏: ${e.message}');
  }
  if (decoded is! Map<String, dynamic>) {
    throw const BackupFormatException('备份根节点必须是 JSON 对象');
  }
  if (decoded['format'] != kBackupFormat) {
    throw BackupFormatException(
      "不支持的备份格式: ${decoded['format']}（旧版无校验和备份已拒绝，请用当前版本重新导出）",
    );
  }
  final formatVersion = decoded['formatVersion'];
  if (formatVersion is! int || formatVersion != kBackupFormatVersion) {
    throw BackupFormatException('不支持的备份格式版本: $formatVersion');
  }
  final schemaVersion = decoded['schemaVersion'];
  if (schemaVersion is! int || schemaVersion < 1 || schemaVersion > kDbVersion) {
    throw UnsupportedSchemaVersionException('未知 schemaVersion: $schemaVersion');
  }
  final exportedAt = decoded['exportedAt'];
  if (exportedAt is! String || DateTime.tryParse(exportedAt) == null) {
    throw const BackupFormatException('缺少合法的 exportedAt 时间戳');
  }
  if (decoded['checksumAlgorithm'] != kBackupChecksumAlgorithm ||
      decoded['checksumEncoding'] != kBackupChecksumEncoding) {
    throw const BackupFormatException('未知的 checksum 算法或编码');
  }
  final expectedChecksum = decoded['checksum'];
  if (expectedChecksum is! String ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedChecksum)) {
    throw const BackupFormatException('缺少合法的 checksum');
  }

  final rawTables = decoded['tables'];
  if (rawTables is! Map<String, dynamic>) {
    throw const BackupFormatException('缺少 tables 数据段');
  }
  final tables = <String, List<Map<String, Object?>>>{};
  for (final entry in rawTables.entries) {
    if (allowedTables != null && !allowedTables.contains(entry.key)) {
      throw BackupFormatException('备份包含不受控的表: ${entry.key}');
    }
    final rows = entry.value;
    if (rows is! List) {
      throw BackupFormatException('表 ${entry.key} 的数据不是数组');
    }
    final parsed = <Map<String, Object?>>[];
    for (final row in rows) {
      if (row is! Map) {
        throw BackupFormatException('表 ${entry.key} 中存在非对象行');
      }
      final map = <String, Object?>{};
      for (final cell in row.entries) {
        final key = cell.key.toString();
        final value = cell.value;
        if (value is! String && value is! num && value is! bool && value != null) {
          throw BackupFormatException('表 ${entry.key} 列 $key 的值类型不合法');
        }
        if (currentColumns != null &&
            (!currentColumns.containsKey(entry.key) ||
                !currentColumns[entry.key]!.contains(key))) {
          throw BackupFormatException('表 ${entry.key} 包含当前库不存在的列: $key');
        }
        map[key] = value;
      }
      parsed.add(map);
    }
    tables[entry.key] = parsed;
  }

  final actualChecksum = computeBackupChecksum(tables);
  if (actualChecksum != expectedChecksum) {
    throw BackupChecksumException(
      '备份 checksum 校验失败（数据可能被篡改或损坏）',
    );
  }

  final rowCounts = <String, int>{};
  for (final entry in tables.entries) {
    rowCounts[entry.key] = entry.value.length;
  }
  final declaredCounts = decoded['rowCounts'];
  if (declaredCounts is Map<String, dynamic>) {
    for (final entry in declaredCounts.entries) {
      if (entry.value != rowCounts[entry.key]) {
        throw BackupFormatException('表 ${entry.key} 行数与统计不一致');
      }
    }
  }

  final manifest = BackupManifest(
    formatVersion: formatVersion,
    schemaVersion: schemaVersion,
    appVersion: decoded['appVersion']?.toString() ?? '',
    exportedAt: exportedAt,
    checksumAlgorithm: kBackupChecksumAlgorithm,
    checksumEncoding: kBackupChecksumEncoding,
    checksum: expectedChecksum,
    rowCounts: rowCounts,
    tables: tables.keys.toList()..sort(),
  );
  return BackupDocument(manifest: manifest, tables: tables);
}
