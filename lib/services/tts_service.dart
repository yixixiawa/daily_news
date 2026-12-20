import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

import '../core/log.dart';

/// 文本转语音服务（flutter_tts）
///
/// 用于"日报摘要 / 新闻条目朗读"。仅本地合成，不上传音频、不依赖网络。
///
/// UI 侧通过 [speaking] 这个 [ValueNotifier] 监听朗读状态，
/// 无需自己在页面里维护布尔量（避免多页面状态不同步）。
class TtsService {
  TtsService._();
  static final TtsService instance = TtsService._();

  final FlutterTts _tts = FlutterTts();
  bool _initialized = false;

  /// 是否正在朗读（可被 UI 监听）
  final ValueNotifier<bool> speaking = ValueNotifier<bool>(false);

  bool get isSpeaking => speaking.value;

  void _setSpeaking(bool v) {
    if (speaking.value == v) return;
    speaking.value = v;
  }

  Future<void> _ensureInit() async {
    if (_initialized) return;
    try {
      await _tts.setLanguage('zh-CN');
      await _tts.setSpeechRate(0.5);
      await _tts.setVolume(1.0);
      await _tts.setPitch(1.0);
      _tts.setCompletionHandler(() => _setSpeaking(false));
      _tts.setErrorHandler((_) => _setSpeaking(false));
      _tts.setCancelHandler(() => _setSpeaking(false));
      _tts.setStartHandler(() => _setSpeaking(true));
    } catch (e, st) {
      // 部分平台 TTS 引擎缺失，静默降级
      AppLog.fail(Layers.tts, '_ensureInit', e, st);
    }
    _initialized = true;
  }

  /// 直接朗读给定文本（先停止当前朗读）。用于"自动播报"等场景。
  Future<void> speak(String text) async {
    return AppLog.trace<void>(Layers.tts, 'speak', () async {
      await _ensureInit();
      if (text.trim().isEmpty) return;
      await _tts.stop();
      await _tts.speak(text);
    }, detail: '${text.length} 字');
  }

  /// 朗读文本；若正在朗读则停止（切换）
  Future<bool> toggle(String text) async {
    return AppLog.trace<bool>(Layers.tts, 'toggle', () async {
      await _ensureInit();
      if (isSpeaking) {
        await stop();
        return false;
      }
      if (text.trim().isEmpty) return false;
      await _tts.stop();
      await _tts.speak(text);
      return true;
    }, detail: '${text.length} 字');
  }

  Future<void> stop() async {
    await AppLog.trace(Layers.tts, 'stop', () async {
      await _tts.stop();
      _setSpeaking(false);
    });
  }
}
