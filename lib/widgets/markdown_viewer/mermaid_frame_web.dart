import 'dart:convert';
import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:quark/utils/mermaid_diagram.dart';
import 'package:web/web.dart' as web;

/// One Mermaid diagram drawn by `mermaidDiagramPage` in an iframe filling the
/// space it is given (#4523).
///
/// The iframe is sandboxed to scripts alone, so the page runs in an opaque
/// origin: it cannot read the app's storage, cookies or token, navigate the
/// app, or open anything. The request travels in the URL's fragment, which
/// never reaches the server. The iframe takes no pointer events, so the
/// document scrolls over it.
class MermaidFrame extends StatefulWidget {
  /// Whether this build can draw diagrams: always, in a browser.
  static bool get isSupported => true;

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
  web.HTMLIFrameElement? _frame;
  late final JSFunction _listener = _onMessage.toJS;

  @override
  void initState() {
    super.initState();
    web.window.addEventListener('message', _listener);
  }

  @override
  void dispose() {
    web.window.removeEventListener('message', _listener);
    super.dispose();
  }

  void _onMessage(web.MessageEvent event) {
    final frame = _frame;
    if (!mounted) return;
    // Only this frame's own page speaks for it.
    if (frame == null ||
        !event.source.strictEquals(frame.contentWindow).toDart) {
      return;
    }
    final data = event.data;
    if (data == null || !data.isA<JSString>()) return;
    final message = parseMermaidMessage((data as JSString).toDart);
    final height = message.height;
    if (message.failed) {
      widget.onError();
    } else if (height != null) {
      widget.onHeight(height);
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = Uri.parse(
      web.document.baseURI,
    ).resolve(ui_web.assetManager.getAssetUrl(mermaidDiagramPage));
    final fragment = Uri.encodeComponent(jsonEncode(widget.request));
    return HtmlElementView.fromTagName(
      tagName: 'iframe',
      onElementCreated: (element) {
        final frame = element as web.HTMLIFrameElement;
        _frame = frame;
        frame.setAttribute('sandbox', 'allow-scripts');
        frame.style
          ..border = 'none'
          ..pointerEvents = 'none';
        frame.src = '$page#$fragment';
      },
    );
  }
}
