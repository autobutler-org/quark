/// Tuning values for the Markdown viewer (#2987).
class MarkdownViewerConfig {
  MarkdownViewerConfig._();

  /// The most bytes of a file the rendered view reads. Markdown is parsed
  /// whole, so a longer file is rendered up to here and says so; the source
  /// view pages through all of it.
  static const int maxBytes = 1024 * 1024;

  /// The longest Mermaid diagram, in characters, the viewer draws (#4523).
  /// Mermaid refuses longer ones itself, so a longer one shows its source.
  static const int maxDiagramLength = 50000;

  /// How long a Mermaid diagram has to report it is drawn before its source
  /// shows instead. A page that never loads, or a label image the page's
  /// policy blocks (Mermaid waits on it forever), would otherwise leave a
  /// loader up for good.
  static const Duration diagramTimeout = Duration(seconds: 20);
}
