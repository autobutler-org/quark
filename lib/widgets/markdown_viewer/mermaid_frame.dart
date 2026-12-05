/// The page that draws a Mermaid diagram, embedded: a sandboxed iframe on
/// web, a web view on iOS and Android. Every other build has no web view, so
/// `MermaidFrame.isSupported` is false there and the diagram's source shows
/// instead (#4523).
library;

export 'package:quark/widgets/markdown_viewer/mermaid_frame_io.dart'
    if (dart.library.js_interop) 'package:quark/widgets/markdown_viewer/mermaid_frame_web.dart';
