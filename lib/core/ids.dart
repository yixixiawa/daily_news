import 'dart:math';

import 'package:crypto/crypto.dart';

/// 本地稳定 ID：时间 + 随机数 + 摘要，不依赖设备标识或网络。
String newLocalId(String prefix) {
  final random = Random.secure();
  final entropy =
      '${DateTime.now().microsecondsSinceEpoch}'
      '-${random.nextInt(1 << 32)}-${random.nextInt(1 << 32)}';
  return '${prefix}_${md5.convert(entropy.codeUnits).toString().substring(0, 20)}';
}
