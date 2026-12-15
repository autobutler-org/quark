import 'package:material_ui/material_ui.dart';

/// Inherited configuration provided when a file viewer or editor is hosted
/// inside the wide-screen Files split view (#3242).
///
/// Pages and shared chromes (`FileRouteChrome`, `FileViewerChrome`) check
/// [maybeOf] to replace their outer `Scaffold` and navigation back chrome with
/// `EmbeddedFileViewerHeader`, route link/conversion opens back into the right
/// pane, and suppress standalone autofocus/Escape-to-close behavior.
class EmbeddedFilePaneScope extends InheritedWidget {
  /// Creates an embedded pane scope around [child].
  const EmbeddedFilePaneScope({
    required this.isSidebarCollapsed,
    required this.onToggleSidebar,
    this.onOpenFullPage,
    this.onDownload,
    this.onEditPlaintext,
    this.onClosePlaintextEdit,
    this.onSelectFilePath,
    this.onCloseViewer,
    this.extraActions = const [],
    required super.child,
    super.key,
  });

  /// Whether the left file tree pane is currently collapsed.
  final bool isSidebarCollapsed;

  /// Collapses or reopens the left file tree pane.
  final VoidCallback onToggleSidebar;

  /// Opens the currently previewed file in its dedicated standalone route.
  final VoidCallback? onOpenFullPage;

  /// Downloads the currently previewed file when the embedded viewer does not
  /// already provide its own download button.
  final VoidCallback? onDownload;

  /// Switches a read-only code or Markdown preview into inline editing.
  final VoidCallback? onEditPlaintext;

  /// Returns from inline plaintext editing back to the read-only preview.
  final VoidCallback? onClosePlaintextEdit;

  /// Selects another file path in the right pane (for in-document links or
  /// freshly converted `.qdoc` files).
  final void Function(String path, String serial)? onSelectFilePath;

  /// Clears or closes the current embedded viewer (e.g., after deletion).
  final VoidCallback? onCloseViewer;

  /// Extra bar actions contributed by the split host (such as "Browse
  /// contents" for archives or "Convert to .qsheet" for spreadsheets).
  final List<Widget> extraActions;

  /// Returns the enclosing [EmbeddedFilePaneScope] and registers a dependency,
  /// or null when rendered as a standalone route.
  static EmbeddedFilePaneScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<EmbeddedFilePaneScope>();

  /// Returns the enclosing [EmbeddedFilePaneScope] without registering a
  /// rebuild dependency, for event handlers and async callbacks.
  static EmbeddedFilePaneScope? maybeOfUnwatched(BuildContext context) =>
      context.getInheritedWidgetOfExactType<EmbeddedFilePaneScope>();

  @override
  bool updateShouldNotify(EmbeddedFilePaneScope oldWidget) =>
      isSidebarCollapsed != oldWidget.isSidebarCollapsed ||
      onToggleSidebar != oldWidget.onToggleSidebar ||
      onOpenFullPage != oldWidget.onOpenFullPage ||
      onDownload != oldWidget.onDownload ||
      onEditPlaintext != oldWidget.onEditPlaintext ||
      onClosePlaintextEdit != oldWidget.onClosePlaintextEdit ||
      onSelectFilePath != oldWidget.onSelectFilePath ||
      onCloseViewer != oldWidget.onCloseViewer ||
      extraActions != oldWidget.extraActions;
}
