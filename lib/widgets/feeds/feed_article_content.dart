import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/services/feed_offline_cache.dart';
import 'package:quark/utils/feed_html_parser.dart';
import 'package:quark/widgets/feeds/feed_article_table.dart';
import 'package:quark/widgets/feeds/feed_details_disclosure.dart';
import 'package:quark/widgets/feeds/feed_proxied_image.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// Pure-Dart sanitized HTML article renderer (#3716).
///
/// Parses the allowlisted HTML produced by `internal/feeds/sanitize.go` into
/// native Flutter widgets without using a WebView and without ever fetching raw
/// third-party `<img src>` URLs. All `<img data-quark-image="...">` assets load
/// exclusively through Quark's authenticated image proxy (unless blocked by
/// [imagePolicy]). External links allow only `http`, `https`, and `mailto`.
class FeedArticleContent extends StatefulWidget {
  /// Creates a safe native renderer for sanitized article [html].
  const FeedArticleContent({
    required this.entryId,
    required this.html,
    required this.fallbackSummary,
    required this.imagePolicy,
    required this.fetchImage,
    this.onOpenLink,
    super.key,
  });

  /// Article ID used to construct authenticated image proxy requests.
  final int entryId;

  /// Sanitized HTML stored for this entry.
  final String html;

  /// Plain-text fallback shown when [html] is empty.
  final String fallbackSummary;

  /// Effective per-feed remote image loading policy (`proxy` default or `block`).
  final FeedImagePolicy imagePolicy;

  /// Authenticated image fetcher backed by `FeedsService.fetchEntryImage`.
  final Future<Uint8List> Function(int entryId, String imageKey) fetchImage;

  /// Optional link opener override (defaults to external browser via `url_launcher`).
  final Future<void> Function(Uri uri)? onOpenLink;

  @override
  State<FeedArticleContent> createState() => _FeedArticleContentState();
}

class _FeedArticleContentState extends State<FeedArticleContent> {
  final List<TapGestureRecognizer> _recognizers = [];
  late List<FeedHtmlNode> _nodes = parseSanitizedFeedHtml(widget.html);

  @override
  void didUpdateWidget(FeedArticleContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.html != widget.html) {
      _nodes = parseSanitizedFeedHtml(widget.html);
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  Future<void> _handleLinkTap(Uri uri) async {
    final override = widget.onOpenLink;
    if (override != null) {
      await override(uri);
      return;
    }
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  TapGestureRecognizer _registerLinkTap(Uri uri) {
    final recognizer = TapGestureRecognizer()
      ..onTap = () => _handleLinkTap(uri);
    _recognizers.add(recognizer);
    return recognizer;
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();
    final tokens = QuarkTokens.of(context);

    if (_nodes.isEmpty) {
      final fallback = widget.fallbackSummary.trim();
      if (fallback.isEmpty) {
        return Text(
          'No article body was provided by this feed. Use "Open original" below to read it on the web.',
          style: TextStyle(
            fontSize: 16,
            height: 1.65,
            color: tokens.secondaryForeground,
          ),
        );
      }
      return SelectionArea(
        child: Text(
          fallback,
          style: TextStyle(
            fontSize: 16,
            height: 1.65,
            color: tokens.foreground,
          ),
        ),
      );
    }

    final renderer = _FeedHtmlRenderer(
      entryId: widget.entryId,
      tokens: tokens,
      imagePolicy: widget.imagePolicy,
      fetchImage: widget.fetchImage,
      registerLinkTap: _registerLinkTap,
    );
    final blocks = renderer.renderBlockList(_nodes);
    if (blocks.isEmpty) {
      return Text(
        'No readable article content was found.',
        style: TextStyle(
          fontSize: 16,
          height: 1.65,
          color: tokens.secondaryForeground,
        ),
      );
    }

    return SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacingMd,
        children: blocks,
      ),
    );
  }
}

class _FeedHtmlRenderer {
  const _FeedHtmlRenderer({
    required this.entryId,
    required this.tokens,
    required this.imagePolicy,
    required this.fetchImage,
    required this.registerLinkTap,
  });

  final int entryId;
  final QuarkTokens tokens;
  final FeedImagePolicy imagePolicy;
  final Future<Uint8List> Function(int entryId, String imageKey) fetchImage;
  final TapGestureRecognizer Function(Uri uri) registerLinkTap;

  static const Set<String> _blockTags = {
    'blockquote',
    'details',
    'div',
    'dl',
    'figcaption',
    'figure',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'hr',
    'img',
    'ol',
    'p',
    'pre',
    'table',
    'ul',
  };

  TextStyle get _bodyStyle =>
      TextStyle(fontSize: 16, height: 1.65, color: tokens.foreground);

  List<Widget> renderBlockList(
    List<FeedHtmlNode> nodes, {
    TextStyle? baseStyle,
  }) {
    final style = baseStyle ?? _bodyStyle;
    final widgets = <Widget>[];
    final inlineBuffer = <FeedHtmlNode>[];

    void flushInline() {
      if (inlineBuffer.isEmpty) return;
      final spans = renderInlineSpans(inlineBuffer, style);
      inlineBuffer.clear();
      if (_hasMeaningfulSpans(spans)) {
        widgets.add(Text.rich(TextSpan(style: style, children: spans)));
      }
    }

    for (final node in nodes) {
      if (_containsBlockNode(node)) {
        flushInline();
        final block = renderSingleBlock(node, style);
        if (block != null) {
          widgets.add(block);
        }
      } else {
        inlineBuffer.add(node);
      }
    }
    flushInline();
    return widgets;
  }

  Widget? renderSingleBlock(FeedHtmlNode node, TextStyle baseStyle) {
    if (node is FeedHtmlText) {
      final text = _collapseInlineWhitespace(node.text).trim();
      if (text.isEmpty) return null;
      return Text(text, style: baseStyle);
    }
    if (node is! FeedHtmlElement) return null;

    switch (node.tag) {
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        return _renderHeading(node);
      case 'p':
        if (_containsBlockNodeList(node.children)) {
          final children = renderBlockList(node.children, baseStyle: baseStyle);
          if (children.isEmpty) return null;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingSm,
            children: children,
          );
        }
        return _renderInlineParagraph(node.children, baseStyle);
      case 'div':
        final children = renderBlockList(node.children, baseStyle: baseStyle);
        if (children.isEmpty) return null;
        return children.length == 1
            ? children.first
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: tokens.spacingSm,
                children: children,
              );
      case 'blockquote':
        final children = renderBlockList(
          node.children,
          baseStyle: baseStyle.copyWith(
            color: tokens.secondaryForeground,
            fontStyle: FontStyle.italic,
          ),
        );
        if (children.isEmpty) return null;
        return Container(
          padding: EdgeInsets.only(
            left: tokens.spacingMd,
            top: tokens.spacingXs,
            bottom: tokens.spacingXs,
          ),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: tokens.primary.withValues(alpha: 0.45),
                width: 3,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingSm,
            children: children,
          ),
        );
      case 'pre':
        final rawCode = _extractPlainText(node.children).trimRight();
        if (rawCode.isEmpty) return null;
        return Container(
          width: double.infinity,
          padding: EdgeInsets.all(tokens.spacingMd),
          decoration: BoxDecoration(
            color: tokens.sidebar,
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            border: Border.all(color: tokens.border),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Text(
              rawCode,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 13.5,
                height: 1.5,
                color: tokens.foreground,
              ),
            ),
          ),
        );
      case 'ul' || 'ol':
        return _renderList(
          node.children,
          ordered: node.tag == 'ol',
          baseStyle: baseStyle,
        );
      case 'dl':
        return _renderDefinitionList(node.children, baseStyle);
      case 'figure':
        final children = renderBlockList(node.children, baseStyle: baseStyle);
        if (children.isEmpty) return null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: tokens.spacingXs,
          children: children,
        );
      case 'figcaption':
        return _renderInlineParagraph(
          node.children,
          baseStyle.copyWith(fontSize: 13, color: tokens.secondaryForeground),
        );
      case 'details':
        return _renderDetails(node, baseStyle);
      case 'table':
        return _renderTable(node, baseStyle);
      case 'hr':
        return Divider(height: 24, thickness: 1, color: tokens.border);
      case 'img':
        return _renderImage(node);
      default:
        final children = renderBlockList(node.children, baseStyle: baseStyle);
        if (children.isEmpty) return null;
        return children.length == 1
            ? children.first
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: tokens.spacingSm,
                children: children,
              );
    }
  }

  Widget? _renderHeading(FeedHtmlElement node) {
    final size = switch (node.tag) {
      'h1' => 24.0,
      'h2' => 20.0,
      'h3' => 18.0,
      'h4' => 16.5,
      'h5' => 15.0,
      _ => 14.0,
    };
    final headingStyle = TextStyle(
      fontSize: size,
      height: 1.3,
      fontWeight: FontWeight.w700,
      color: tokens.foreground,
    );
    final spans = renderInlineSpans(node.children, headingStyle);
    if (!_hasMeaningfulSpans(spans)) return null;
    return Padding(
      padding: EdgeInsets.only(top: tokens.spacingXs),
      child: Text.rich(TextSpan(style: headingStyle, children: spans)),
    );
  }

  Widget? _renderInlineParagraph(
    List<FeedHtmlNode> children,
    TextStyle baseStyle,
  ) {
    final spans = renderInlineSpans(children, baseStyle);
    if (!_hasMeaningfulSpans(spans)) return null;
    return Text.rich(TextSpan(style: baseStyle, children: spans));
  }

  Widget? _renderList(
    List<FeedHtmlNode> children, {
    required bool ordered,
    required TextStyle baseStyle,
  }) {
    final items = <Widget>[];
    var index = 1;
    for (final child in children) {
      if (child is! FeedHtmlElement || child.tag != 'li') continue;
      final marker = ordered ? '${index++}.' : '•';
      final content = renderBlockList(child.children, baseStyle: baseStyle);
      if (content.isEmpty) continue;
      items.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: tokens.spacingSm,
          children: [
            SizedBox(
              width: ordered ? 26 : 16,
              child: Text(
                marker,
                style: baseStyle.copyWith(
                  fontWeight: FontWeight.w600,
                  color: tokens.secondaryForeground,
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: tokens.spacingXs,
                children: content,
              ),
            ),
          ],
        ),
      );
    }
    if (items.isEmpty) return null;
    return Padding(
      padding: EdgeInsets.only(left: tokens.spacingXs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacingXs,
        children: items,
      ),
    );
  }

  Widget? _renderDefinitionList(
    List<FeedHtmlNode> children,
    TextStyle baseStyle,
  ) {
    final rows = <Widget>[];
    for (final child in children) {
      if (child is! FeedHtmlElement) continue;
      if (child.tag == 'dt') {
        final w = _renderInlineParagraph(
          child.children,
          baseStyle.copyWith(fontWeight: FontWeight.w600),
        );
        if (w != null) rows.add(w);
      } else if (child.tag == 'dd') {
        final blocks = renderBlockList(child.children, baseStyle: baseStyle);
        if (blocks.isNotEmpty) {
          rows.add(
            Padding(
              padding: EdgeInsets.only(left: tokens.spacingMd),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: tokens.spacingXs,
                children: blocks,
              ),
            ),
          );
        }
      }
    }
    if (rows.isEmpty) return null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingXs,
      children: rows,
    );
  }

  Widget _renderDetails(FeedHtmlElement node, TextStyle baseStyle) {
    var summaryText = 'Details';
    final bodyNodes = <FeedHtmlNode>[];
    for (final child in node.children) {
      if (child is FeedHtmlElement && child.tag == 'summary') {
        final extracted = _extractPlainText(child.children).trim();
        if (extracted.isNotEmpty) {
          summaryText = extracted;
        }
      } else {
        bodyNodes.add(child);
      }
    }
    return FeedDetailsDisclosure(
      summary: summaryText,
      initiallyExpanded: node.attributes.containsKey('open'),
      children: renderBlockList(bodyNodes, baseStyle: baseStyle),
    );
  }

  Widget _renderTable(FeedHtmlElement node, TextStyle baseStyle) {
    Widget? captionWidget;
    final rows = <FeedTableRowData>[];

    void collectRows(List<FeedHtmlNode> children, {required bool headerGroup}) {
      for (final child in children) {
        if (child is! FeedHtmlElement) continue;
        switch (child.tag) {
          case 'caption':
            captionWidget = _renderInlineParagraph(
              child.children,
              baseStyle.copyWith(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: tokens.secondaryForeground,
              ),
            );
          case 'thead':
            collectRows(child.children, headerGroup: true);
          case 'tbody' || 'tfoot':
            collectRows(child.children, headerGroup: false);
          case 'tr':
            final cellWidgets = <Widget>[];
            var hasHeaderCell = headerGroup;
            for (final cell in child.children) {
              if (cell is! FeedHtmlElement) continue;
              if (cell.tag != 'th' && cell.tag != 'td') continue;
              if (cell.tag == 'th') hasHeaderCell = true;
              final cellStyle = baseStyle.copyWith(
                fontSize: 14,
                fontWeight: cell.tag == 'th'
                    ? FontWeight.w600
                    : FontWeight.w400,
              );
              final cellBlocks = renderBlockList(
                cell.children,
                baseStyle: cellStyle,
              );
              cellWidgets.add(
                cellBlocks.isEmpty
                    ? const SizedBox.shrink()
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        spacing: tokens.spacingXs,
                        children: cellBlocks,
                      ),
              );
            }
            if (cellWidgets.isNotEmpty) {
              rows.add(
                FeedTableRowData(cells: cellWidgets, isHeader: hasHeaderCell),
              );
            }
        }
      }
    }

    collectRows(node.children, headerGroup: false);
    return FeedArticleTable(caption: captionWidget, rows: rows);
  }

  Widget? _renderImage(FeedHtmlElement node) {
    final key = safeFeedImageKey(node.attributes['data-quark-image']);
    final alt = (node.attributes['alt'] ?? '').trim();
    final title = (node.attributes['title'] ?? '').trim();
    if (key == null) {
      // Never load raw third-party URLs. Only show textual alt note if present.
      if (alt.isEmpty) return null;
      return Text(
        '[$alt]',
        style: TextStyle(
          fontSize: 13,
          fontStyle: FontStyle.italic,
          color: tokens.secondaryForeground,
        ),
      );
    }
    return FeedProxiedImage(
      entryId: entryId,
      imageKey: key,
      alt: alt,
      title: title,
      policy: imagePolicy,
      fetchImage: fetchImage,
    );
  }

  List<InlineSpan> renderInlineSpans(
    List<FeedHtmlNode> nodes,
    TextStyle currentStyle, {
    Uri? activeLink,
  }) {
    final spans = <InlineSpan>[];
    for (final node in nodes) {
      if (node is FeedHtmlText) {
        final normalized = _collapseInlineWhitespace(node.text);
        if (normalized.isEmpty) continue;
        spans.add(
          TextSpan(
            text: normalized,
            style: currentStyle,
            recognizer: activeLink == null ? null : registerLinkTap(activeLink),
          ),
        );
      } else if (node is FeedHtmlElement) {
        switch (node.tag) {
          case 'br':
            spans.add(TextSpan(text: '\n', style: currentStyle));
          case 'a':
            final linkUri = safeFeedLinkUri(node.attributes['href']);
            final linkStyle = linkUri == null
                ? currentStyle
                : currentStyle.copyWith(
                    color: tokens.primary,
                    decoration: TextDecoration.underline,
                    decorationColor: tokens.primary,
                  );
            spans.addAll(
              renderInlineSpans(
                node.children,
                linkStyle,
                activeLink: linkUri ?? activeLink,
              ),
            );
          case 'strong' || 'b':
            spans.addAll(
              renderInlineSpans(
                node.children,
                currentStyle.copyWith(fontWeight: FontWeight.w700),
                activeLink: activeLink,
              ),
            );
          case 'em' || 'i' || 'cite':
            spans.addAll(
              renderInlineSpans(
                node.children,
                currentStyle.copyWith(fontStyle: FontStyle.italic),
                activeLink: activeLink,
              ),
            );
          case 'u' || 'ins':
            spans.addAll(
              renderInlineSpans(
                node.children,
                currentStyle.copyWith(decoration: TextDecoration.underline),
                activeLink: activeLink,
              ),
            );
          case 'del' || 's':
            spans.addAll(
              renderInlineSpans(
                node.children,
                currentStyle.copyWith(decoration: TextDecoration.lineThrough),
                activeLink: activeLink,
              ),
            );
          case 'code':
            spans.addAll(
              renderInlineSpans(
                node.children,
                currentStyle.copyWith(
                  fontFamily: 'monospace',
                  fontSize: (currentStyle.fontSize ?? 16) * 0.9,
                  backgroundColor: tokens.sidebar,
                ),
                activeLink: activeLink,
              ),
            );
          case 'mark':
            spans.addAll(
              renderInlineSpans(
                node.children,
                currentStyle.copyWith(
                  backgroundColor: tokens.warning.withValues(alpha: 0.25),
                ),
                activeLink: activeLink,
              ),
            );
          case 'sub' || 'sup':
            spans.addAll(
              renderInlineSpans(
                node.children,
                currentStyle.copyWith(
                  fontSize: (currentStyle.fontSize ?? 16) * 0.78,
                ),
                activeLink: activeLink,
              ),
            );
          case 'small':
            spans.addAll(
              renderInlineSpans(
                node.children,
                currentStyle.copyWith(
                  fontSize: (currentStyle.fontSize ?? 16) * 0.85,
                  color: tokens.secondaryForeground,
                ),
                activeLink: activeLink,
              ),
            );
          case 'q':
            spans.add(TextSpan(text: '“', style: currentStyle));
            spans.addAll(
              renderInlineSpans(
                node.children,
                currentStyle,
                activeLink: activeLink,
              ),
            );
            spans.add(TextSpan(text: '”', style: currentStyle));
          default:
            spans.addAll(
              renderInlineSpans(
                node.children,
                currentStyle,
                activeLink: activeLink,
              ),
            );
        }
      }
    }
    return spans;
  }

  static bool _containsBlockNode(FeedHtmlNode node) {
    if (node is! FeedHtmlElement) return false;
    if (_blockTags.contains(node.tag)) return true;
    return _containsBlockNodeList(node.children);
  }

  static bool _containsBlockNodeList(List<FeedHtmlNode> nodes) {
    for (final child in nodes) {
      if (_containsBlockNode(child)) return true;
    }
    return false;
  }

  static bool _hasMeaningfulSpans(List<InlineSpan> spans) {
    for (final span in spans) {
      if (span is TextSpan) {
        final text = span.text ?? '';
        if (text.trim().isNotEmpty || text.contains('\n')) return true;
        if (span.children != null && _hasMeaningfulSpans(span.children!)) {
          return true;
        }
      }
    }
    return false;
  }

  static String _collapseInlineWhitespace(String raw) =>
      raw.replaceAll(RegExp(r'\s+'), ' ');

  static String _extractPlainText(List<FeedHtmlNode> nodes) {
    final buffer = StringBuffer();
    for (final node in nodes) {
      if (node is FeedHtmlText) {
        buffer.write(node.text);
      } else if (node is FeedHtmlElement) {
        if (node.tag == 'br') {
          buffer.write('\n');
        } else {
          buffer.write(_extractPlainText(node.children));
        }
      }
    }
    return buffer.toString();
  }
}
