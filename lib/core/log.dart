import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 跨层调用日志：用于在出问题时快速定位"失败发生在哪一层"。
///
/// 日志同时输出到：
///  - 控制台（debugPrint，调试模式下始终启用）
///  - 文件 <应用文档目录>/app_debug.log（便于从设备/模拟器拉取排查）
///
/// 每一行格式： `HH:MM:SS.mmm [LEVEL] [LAYER] 消息`
///   LEVEL: ENTER / EXIT / ERROR / INFO / WARN
///   LAYER: UI / STATE / SVC·AI / SVC·DB / SVC·LLM / SVC·KEY / SVC·PREF /
///          SVC·SEC / SVC·NOTIFY / SVC·TTS / SVC·SHARE / NET
///
/// 典型用法：
///  - AppLog.enter(layer, method, [detail])           进入某层某方法
///  - AppLog.exit(layer, method, [detail])            正常返回
///  - AppLog.fail(layer, method, error, stack)        调用失败（含堆栈）
///  - AppLog.info(layer, msg) / AppLog.warn(layer, msg)
///  - await AppLog.trace(layer, method, () async {...})  包裹一次完整调用，
///    自动记录进出/失败，并把异常原样抛出给上层继续处理。
class AppLog {
  AppLog._();

  static bool consoleEnabled = kDebugMode;
  static bool fileEnabled = kDebugMode;
  static File? _file;
  static bool _initDone = false;

  /// 必须在 runApp 之前 await 一次以准备文件日志（失败不影响控制台输出）。
  static Future<void> init() async {
    if (_initDone) return;
    _initDone = true;
    if (!fileEnabled) return;
    try {
      final dir = await getApplicationDocumentsDirectory();
      _file = File('${dir.path}/app_debug.log');
    } catch (_) {
      _file = null;
    }
  }

  /// 当前日志文件（null = 未初始化 / 平台不支持）
  static File? get logFile => _file;

  /// 读取日志文本：返回最新的 [maxLines] 行，按「最新在前」排列
  ///
  /// 文件不存在 / 不可读时返回空串，调用方据此展示空态。
  static Future<String> readLog({int maxLines = 500}) async {
    final f = _file;
    if (f == null || !f.existsSync()) return '';
    try {
      final lines = f.readAsLinesSync();
      final start = lines.length > maxLines ? lines.length - maxLines : 0;
      final tail = lines.sublist(start).reversed.toList();
      return tail.join('\n');
    } catch (_) {
      return '';
    }
  }

  /// 清空日志文件（用于「重新开始排查」）
  static bool clearLog() {
    try {
      _file?.writeAsStringSync('');
      return true;
    } catch (_) {
      return false;
    }
  }

  static String _ts() {
    final n = DateTime.now();
    return '${n.hour.toString().padLeft(2, '0')}:'
        '${n.minute.toString().padLeft(2, '0')}:'
        '${n.second.toString().padLeft(2, '0')}.'
        '${n.millisecond.toString().padLeft(3, '0')}';
  }

  static void _emit(String level, String layer, String msg) {
    final line = '${_ts()} [$level] [$layer] $msg';
    if (consoleEnabled) debugPrint(line);
    if (fileEnabled && _file != null) {
      try {
        _file!.writeAsStringSync('$line\n', mode: FileMode.append);
      } catch (_) {
        // 日志写入失败不应影响主流程
      }
    }
  }

  static void enter(String layer, String method, [String? detail]) =>
      _emit('ENTER', layer, '▶ $method${detail != null ? ' · $detail' : ''}');

  static void exit(String layer, String method, [String? detail]) =>
      _emit('EXIT ', layer, '✔ $method${detail != null ? ' · $detail' : ''}');

  static void fail(
    String layer,
    String method,
    Object error, [
    StackTrace? stack,
  ]) {
    _emit('ERROR', layer, '✖ $method 失败 · $error');
    if (kDebugMode && stack != null) {
      const sep = '──────────── 堆栈 ────────────';
      if (consoleEnabled) {
        debugPrint(sep);
        debugPrint(stack.toString());
      }
      if (fileEnabled && _file != null) {
        try {
          _file!
            ..writeAsStringSync('$sep\n', mode: FileMode.append)
            ..writeAsStringSync('$stack\n', mode: FileMode.append);
        } catch (_) {}
      }
    }
  }

  static void info(String layer, String msg) => _emit('INFO ', layer, msg);

  static void warn(String layer, String msg) => _emit('WARN ', layer, msg);

  /// 包裹一次完整调用：记录进入/正常退出/失败，并把异常原样抛出。
  static Future<T> trace<T>(
    String layer,
    String method,
    Future<T> Function() fn, {
    String? detail,
  }) async {
    enter(layer, method, detail);
    try {
      final r = await fn();
      exit(layer, method, detail);
      return r;
    } catch (e, st) {
      fail(layer, method, e, st);
      rethrow;
    }
  }
}

/// 各层标签（显示在日志 [LAYER] 字段，便于按层过滤）。
class Layers {
  static const ui = 'UI';
  static const state = 'STATE';
  static const ai = 'SVC·AI';
  static const db = 'SVC·DB';
  static const llm = 'SVC·LLM';
  static const apiKey = 'SVC·KEY';
  static const pref = 'SVC·PREF';
  static const sec = 'SVC·SEC';
  static const notify = 'SVC·NOTIFY';
  static const tts = 'SVC·TTS';
  static const share = 'SVC·SHARE';
  static const net = 'NET';
  static const collector = 'SVC·COLLECT';
  static const extraction = 'SVC·EXTRACT';
  static const article = 'SVC·ARTICLE';
}
