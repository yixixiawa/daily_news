import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' show parse, parseFragment;

import 'content_normalizer.dart';

/// 清理不可信 HTML：移除导航、广告、脚本、侧栏与评论区，保留正文文本。
/// 所有用户站点返回的内容均按不可信数据处理，只提取纯文本。
class HtmlCleaner {
  HtmlCleaner._();

  static const _dropTags = <String>{
    'script',
    'style',
    'noscript',
    'iframe',
    'svg',
    'canvas',
    'video',
    'audio',
    'form',
    'button',
    'input',
    'select',
    'textarea',
    'nav',
    'header',
    'footer',
    'aside',
    'template',
    'object',
    'embed',
    'link',
    'meta',
  };

  static const _dropRoles = <String>{
    'navigation',
    'banner',
    'contentinfo',
    'complementary',
    'search',
    'dialog',
  };

  static const _dropHints = <String>{
    'advert',
    'ads',
    'ad-',
    '-ad',
    'sponsor',
    'promo',
    'popup',
    'cookie',
    'sidebar',
    'navbar',
    'nav-',
    'breadcrumb',
    'menu',
    'share',
    'social',
    'comment',
    'related',
    'recommend',
    'footer',
    'header',
    'toolbar',
    'newsletter',
    'subscribe',
    'login',
    'copyright',
  };

  static const _blockTags = <String>{
    'p',
    'div',
    'section',
    'article',
    'main',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'li',
    'ul',
    'ol',
    'blockquote',
    'pre',
    'tr',
    'table',
    'figure',
    'figcaption',
    'hr',
    'br',
    'address',
    'dl',
    'dt',
    'dd',
  };

  /// 清洗完整网页 HTML 并返回可读正文文本。
  static String clean(String html) {
    final document = parse(html);
    final root = document.body ?? document.documentElement;
    if (root == null) return '';
    _prune(root);
    return ContentNormalizer.normalizeWhitespace(_textOf(root));
  }

  /// 清洗 RSS/Atom 描述中的 HTML 片段（常见为转义后的 HTML）。
  static String cleanFragment(String fragment) {
    if (!fragment.contains('<')) {
      return ContentNormalizer.normalizeWhitespace(fragment);
    }
    final nodes = parseFragment(fragment).nodes.toList();
    final holder = dom.Element.tag('div')..nodes.addAll(nodes);
    _prune(holder);
    return ContentNormalizer.normalizeWhitespace(_textOf(holder));
  }

  /// 只做实体解码与空白标准化（用于纯文本标题等字段）。
  static String plainText(String raw) =>
      ContentNormalizer.normalizeWhitespace(parseFragment(raw).text ?? raw);

  static void _prune(dom.Element root) {
    final all = root.querySelectorAll('*').toList();
    for (final element in all) {
      if (element.parent == null) continue;
      final tag = (element.localName ?? '').toLowerCase();
      if (_dropTags.contains(tag)) {
        element.remove();
        continue;
      }
      final role = element.attributes['role']?.toLowerCase() ?? '';
      if (_dropRoles.contains(role)) {
        element.remove();
        continue;
      }
      final classes = element.classes.map((c) => c.toLowerCase());
      final id = (element.attributes['id'] ?? '').toLowerCase();
      final ariaHidden = element.attributes['aria-hidden']?.toLowerCase();
      if (ariaHidden == 'true' ||
          classes.any(_isNoiseHint) ||
          _isNoiseHint(id)) {
        element.remove();
      }
    }
  }

  static bool _isNoiseHint(String value) =>
      _dropHints.any((hint) => value.contains(hint));

  static String _textOf(dom.Node node) {
    final buf = StringBuffer();
    void walk(dom.Node current) {
      if (current is dom.Text) {
        buf.write(current.text);
        return;
      }
      if (current is dom.Element) {
        final isBlock = _blockTags.contains(
          (current.localName ?? '').toLowerCase(),
        );
        if (isBlock) buf.write('\n');
        for (final child in current.nodes) {
          walk(child);
        }
        if (isBlock) buf.write('\n');
        return;
      }
      for (final child in current.nodes) {
        walk(child);
      }
    }

    walk(node);
    return buf.toString();
  }
}
