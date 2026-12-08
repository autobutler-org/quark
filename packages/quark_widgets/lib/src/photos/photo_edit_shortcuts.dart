import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// The photo editor's keyboard shortcuts (#4205), around [child]: Ctrl+Z or
/// Cmd+Z to undo, Ctrl+Shift+Z or Cmd+Shift+Z to redo, and `\` to switch
/// between the edit and the original.
///
/// It takes focus when it appears, so the keys work without clicking first.
/// A text field inside it keeps its own keys while it has focus. A null
/// callback leaves its keys alone.
///
/// Key prefixes: none of its own.
///
/// ```dart
/// PhotoEditShortcuts(
///   onUndo: controller.undo,
///   onRedo: controller.redo,
///   onToggleOriginal: controller.toggleOriginal,
///   child: editor,
/// );
/// ```
class PhotoEditShortcuts extends StatelessWidget {
  /// Wraps [child] with the editor's shortcuts.
  const PhotoEditShortcuts({
    required this.child,
    this.onUndo,
    this.onRedo,
    this.onToggleOriginal,
    super.key,
  });

  /// The editor.
  final Widget child;

  /// Called for Ctrl+Z or Cmd+Z.
  final VoidCallback? onUndo;

  /// Called for Ctrl+Shift+Z or Cmd+Shift+Z.
  final VoidCallback? onRedo;

  /// Called for `\`.
  final VoidCallback? onToggleOriginal;

  @override
  Widget build(BuildContext context) {
    final onUndo = this.onUndo;
    final onRedo = this.onRedo;
    return CallbackShortcuts(
      bindings: {
        if (onUndo != null) ...{
          const SingleActivator(LogicalKeyboardKey.keyZ, control: true): onUndo,
          const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): onUndo,
        },
        if (onRedo != null) ...{
          const SingleActivator(
            LogicalKeyboardKey.keyZ,
            control: true,
            shift: true,
          ): onRedo,
          const SingleActivator(
            LogicalKeyboardKey.keyZ,
            meta: true,
            shift: true,
          ): onRedo,
        },
        const SingleActivator(LogicalKeyboardKey.backslash): ?onToggleOriginal,
      },
      child: Focus(autofocus: true, child: child),
    );
  }
}
