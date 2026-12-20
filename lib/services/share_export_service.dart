import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../core/log.dart';
import '../models/daily_report.dart';

/// 日报分享与导出服务
///
/// - 文本分享：直接调用系统分享面板
/// - 导出 Markdown / PDF 文件：写入应用文档目录后通过系统分享面板发送
class ShareExportService {
  ShareExportService._();
  static final ShareExportService instance = ShareExportService._();

  String _plainText(DailyReport r) => '''
${r.title}
日期：${r.reportDate}

${r.summary}

${r.content}

关键词：${r.keywords.join('、')}
来源：${r.sources.isEmpty ? '（无）' : r.sources.join('\n')}
''';

  String _markdown(DailyReport r) => _plainText(r);

  /// 系统分享：纯文本
  Future<void> shareText(DailyReport r) async {
    await AppLog.trace(Layers.share, 'shareText', () async {
      await SharePlus.instance.share(
        ShareParams(text: _plainText(r), subject: r.title),
      );
    });
  }

  /// 分享任意文本（新闻详情条目等，非整篇日报）
  Future<void> shareRawText(String text, {String? subject}) async {
    await AppLog.trace(Layers.share, 'shareRawText', () async {
      await SharePlus.instance.share(
        ShareParams(text: text, subject: subject),
      );
    });
  }

  /// 导出 Markdown 文件并分享
  Future<void> exportMarkdown(DailyReport r) async {
    await AppLog.trace(Layers.share, 'exportMarkdown', () async {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/早报_${r.reportDate}.md');
      await file.writeAsString(_markdown(r));
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          subject: r.title,
          text: '我的个性化早报（${r.reportDate}）',
        ),
      );
    });
  }

  /// 导出 PDF 文件并分享（本地生成，不依赖网络）
  Future<void> exportPdf(DailyReport r) async {
    await AppLog.trace(Layers.share, 'exportPdf', () async {
      final pdf = pw.Document();
      final baseStyle = const pw.TextStyle(fontSize: 12, lineSpacing: 1.5);
      final titleStyle =
          pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold);

      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(32),
          build: (context) => [
            pw.Text(r.title, style: titleStyle),
            pw.SizedBox(height: 4),
            pw.Text('日期：${r.reportDate}', style: baseStyle),
            pw.SizedBox(height: 12),
            if (r.summary.isNotEmpty) ...[
              pw.Text('摘要',
                  style: const pw.TextStyle(fontWeight: pw.FontWeight.bold)),
              pw.Text(r.summary, style: baseStyle),
              pw.SizedBox(height: 12),
            ],
            pw.Text('正文',
                style: const pw.TextStyle(fontWeight: pw.FontWeight.bold)),
            ..._renderContent(r.content, baseStyle),
            pw.SizedBox(height: 12),
            if (r.keywords.isNotEmpty)
              pw.Text('关键词：${r.keywords.join('、')}', style: baseStyle),
            if (r.sources.isNotEmpty) ...[
              pw.SizedBox(height: 8),
              pw.Text('来源：${r.sources.join('、')}', style: baseStyle),
            ],
          ],
        ),
      );

      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/早报_${r.reportDate}.pdf');
      await file.writeAsBytes(await pdf.save());
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          subject: r.title,
          text: '我的个性化早报（${r.reportDate}）',
        ),
      );
    });
  }

  /// 将 Markdown 内容按行转为 PDF 文本片段（简单处理标题/列表）
  List<pw.Widget> _renderContent(String content, pw.TextStyle style) {
    final lines = content.split('\n');
    return lines.where((l) => l.trim().isNotEmpty).map((line) {
      final text = line.trim();
      if (text.startsWith('## ')) {
        return pw.Padding(
          padding: const pw.EdgeInsets.only(top: 8),
          child: pw.Text(text.substring(3),
              style: style.copyWith(
                  fontSize: 14, fontWeight: pw.FontWeight.bold)),
        );
      }
      if (text.startsWith('# ')) {
        return pw.Padding(
          padding: const pw.EdgeInsets.only(top: 8),
          child: pw.Text(text.substring(2),
              style: style.copyWith(
                  fontSize: 16, fontWeight: pw.FontWeight.bold)),
        );
      }
      if (text.startsWith('- ') || text.startsWith('* ')) {
        return pw.Padding(
          padding: const pw.EdgeInsets.only(left: 12),
          child: pw.Text('• ${text.substring(2)}', style: style),
        );
      }
      return pw.Text(text, style: style);
    }).toList();
  }
}
