import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/markdown_viewer_config.dart';
import 'package:quark/utils/mermaid_diagram.dart';
import 'package:quark/widgets/markdown_viewer/mermaid_frame.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Builds the embedded page that draws [request], reporting the drawn
/// height to [onHeight] or a failure to [onError]. A test passes a fake.
typedef MermaidFrameBuilder =
    Widget Function(
      Map<String, Object> request,
      ValueChanged<double> onHeight,
      VoidCallback onError,
    );

/// A ```` ```mermaid ```` block in a Markdown file, drawn as a diagram
/// (#4523) in the app's colors, as wide as the text column. A loader holds
/// its place until the diagram reports its height, and a wide diagram scales
/// down to fit.
///
/// It shows [fallback], the block's source as code, where it cannot draw:
/// on a build without a web view (the desktop apps), for a diagram longer
/// than `MarkdownViewerConfig.maxDiagramLength`, and when Mermaid cannot
/// parse it or has not drawn it within `MarkdownViewerConfig.diagramTimeout`.
/// All but the first say why under the source.
///
/// Key prefixes: `markdown_viewer_diagram` on the drawn diagram,
/// `markdown_viewer_diagram_note` on the note under a fallback.
class MarkdownViewerDiagram extends StatefulWidget {
  /// The diagram's Mermaid source.
  final String source;

  /// The view's own rendering of the block, shown when the diagram is not
  /// drawn.
  final Widget fallback;

  /// Embeds the drawing page; null uses `MermaidFrame` where the build has a
  /// web view and shows [fallback] where it does not.
  final MermaidFrameBuilder? frameBuilder;

  const MarkdownViewerDiagram({
    required this.source,
    required this.fallback,
    this.frameBuilder,
    super.key,
  });

  /// The height held for a diagram until it reports its own.
  static const double placeholderHeight = 160;

  @override
  State<MarkdownViewerDiagram> createState() => _MarkdownViewerDiagramState();
}

class _MarkdownViewerDiagramState extends State<MarkdownViewerDiagram> {
  double? _height;
  bool _failed = false;
  Timer? _timeout;

  @override
  void initState() {
    super.initState();
    _startTimeout();
  }

  @override
  void didUpdateWidget(MarkdownViewerDiagram oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) {
      _height = null;
      _failed = false;
      _startTimeout();
    }
  }

  @override
  void dispose() {
    _timeout?.cancel();
    super.dispose();
  }

  void _startTimeout() {
    _timeout?.cancel();
    _timeout = Timer(MarkdownViewerConfig.diagramTimeout, () {
      if (mounted && _height == null) setState(() => _failed = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final frameBuilder =
        widget.frameBuilder ??
        (MermaidFrame.isSupported
            ? (request, onHeight, onError) => MermaidFrame(
                request: request,
                onHeight: onHeight,
                onError: onError,
              )
            : null);
    if (frameBuilder == null) return widget.fallback;
    final note = widget.source.length > MarkdownViewerConfig.maxDiagramLength
        ? Errors.diagramTooLarge
        : _failed
        ? Errors.diagramNotDrawn
        : null;
    if (note != null) {
      final quark = QuarkTokens.of(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: quark.spacingXs,
        children: [
          widget.fallback,
          Text(
            note,
            key: const ValueKey('markdown_viewer_diagram_note'),
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: quark.mutedForeground),
          ),
        ],
      );
    }

    final request = mermaidRequest(
      source: widget.source,
      tokens: QuarkTokens.of(context),
      brightness: Theme.of(context).brightness,
    );
    final height = _height;
    return SizedBox(
      key: const ValueKey('markdown_viewer_diagram'),
      height: height ?? MarkdownViewerDiagram.placeholderHeight,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // A new request (the theme changed) draws in a new page.
          KeyedSubtree(
            key: ValueKey(jsonEncode(request)),
            child: frameBuilder(
              request,
              (height) {
                _timeout?.cancel();
                if (mounted && height != _height) {
                  setState(() => _height = height);
                }
              },
              () {
                if (mounted) setState(() => _failed = true);
              },
            ),
          ),
          if (height == null) const Center(child: QuarkLoader(size: 20)),
        ],
      ),
    );
  }
}
