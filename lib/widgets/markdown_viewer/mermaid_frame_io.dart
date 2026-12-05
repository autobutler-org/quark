import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:quark/utils/mermaid_diagram.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// One Mermaid diagram drawn by `mermaidDiagramPage` in a web view filling
/// the space it is given (#4523).
///
/// The page loads from the app's own assets and the web view goes nowhere
/// else: every navigation away from it is refused. It takes no gestures, so
/// the document scrolls over it.
class MermaidFrame extends StatefulWidget {
  /// Whether this build can draw diagrams: on iOS and Android, which have a
  /// web view. The desktop builds show the diagram's source instead.
  static bool get isSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// What to draw: a `mermaidRequest`.
  final Map<String, Object> request;

  /// Called with the drawn diagram's height, in logical pixels, once it is
  /// drawn and whenever it changes.
  final ValueChanged<double> onHeight;

  /// Called when the diagram cannot be drawn.
  final VoidCallback onError;

  /// Creates the frame drawing [request].
  const MermaidFrame({
    required this.request,
    required this.onHeight,
    required this.onError,
    super.key,
  });

  @override
  State<MermaidFrame> createState() => _MermaidFrameState();
}

class _MermaidFrameState extends State<MermaidFrame> {
  late final WebViewController _controller = WebViewController()
    ..setJavaScriptMode(JavaScriptMode.unrestricted)
    ..setBackgroundColor(const Color(0x00000000))
    ..enableZoom(false)
    ..addJavaScriptChannel('QuarkMermaid', onMessageReceived: _onMessage)
    ..setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: (request) =>
            Uri.tryParse(request.url)?.path.endsWith(mermaidDiagramPage) ??
                false
            ? NavigationDecision.navigate
            : NavigationDecision.prevent,
        // The request is JSON, so it reaches the page as a literal, never as
        // code.
        onPageFinished: (_) => _controller.runJavaScript(
          'quarkRender(${jsonEncode(widget.request)});',
        ),
        onWebResourceError: (error) {
          if (mounted && (error.isForMainFrame ?? true)) widget.onError();
        },
      ),
    )
    ..loadFlutterAsset(mermaidDiagramPage);

  void _onMessage(JavaScriptMessage message) {
    if (!mounted) return;
    final parsed = parseMermaidMessage(message.message);
    final height = parsed.height;
    if (parsed.failed) {
      widget.onError();
    } else if (height != null) {
      widget.onHeight(height);
    }
  }

  @override
  Widget build(BuildContext context) => WebViewWidget(controller: _controller);
}
