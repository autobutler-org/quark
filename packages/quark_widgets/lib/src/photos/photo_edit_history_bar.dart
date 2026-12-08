import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_bar_icon_button.dart';

/// The photo editor's history row (#4205): **Undo**, **Redo**, and
/// **Show original**, the before and after.
///
/// Show original works two ways. A tap toggles it, for a mouse or a
/// keyboard; pressing and holding shows the original only while the finger
/// is down, and lets go back to the edit. Either way the outcome goes out
/// through [onShowOriginalChanged]; whether the original is showing is the
/// caller's [showingOriginal].
///
/// A null [onUndo] or [onRedo] renders that button disabled, so the row keeps
/// its shape as history comes and goes.
///
/// Key prefixes: `photo_edit_undo`, `photo_edit_redo` and
/// `photo_edit_show_original`.
///
/// ```dart
/// PhotoEditHistoryBar(
///   onUndo: controller.canUndo ? controller.undo : null,
///   onRedo: controller.canRedo ? controller.redo : null,
///   showingOriginal: controller.showingOriginal,
///   onShowOriginalChanged: controller.setShowingOriginal,
/// );
/// ```
class PhotoEditHistoryBar extends StatefulWidget {
  /// Creates the row.
  const PhotoEditHistoryBar({
    required this.onUndo,
    required this.onRedo,
    required this.showingOriginal,
    required this.onShowOriginalChanged,
    super.key,
  });

  /// Steps back one change. Null when there is nothing to undo.
  final VoidCallback? onUndo;

  /// Steps forward one change. Null when there is nothing to redo.
  final VoidCallback? onRedo;

  /// Whether the photo shows as it was before the edit.
  final bool showingOriginal;

  /// Called with true to show the original and false to go back to the
  /// edit: on a tap, the opposite of [showingOriginal]; on a press and hold,
  /// true as it starts and false as it ends.
  final ValueChanged<bool> onShowOriginalChanged;

  @override
  State<PhotoEditHistoryBar> createState() => _PhotoEditHistoryBarState();
}

/// Holds whether a press and hold is showing the original, so letting go
/// ends it and a plain tap does not.
class _PhotoEditHistoryBarState extends State<PhotoEditHistoryBar> {
  bool _holding = false;

  void _release() {
    if (!_holding) return;
    _holding = false;
    widget.onShowOriginalChanged(false);
  }

  @override
  Widget build(BuildContext context) {
    final showing = widget.showingOriginal;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        QuarkBarIconButton(
          key: const ValueKey('photo_edit_undo'),
          icon: QuarkIcons.undo,
          tooltip: 'Undo',
          onPressed: widget.onUndo,
        ),
        QuarkBarIconButton(
          key: const ValueKey('photo_edit_redo'),
          icon: QuarkIcons.redo,
          tooltip: 'Redo',
          onPressed: widget.onRedo,
        ),
        Listener(
          onPointerUp: (_) => _release(),
          onPointerCancel: (_) => _release(),
          child: QuarkBarIconButton(
            key: const ValueKey('photo_edit_show_original'),
            icon: showing ? QuarkIcons.visibility_off : QuarkIcons.visibility,
            tooltip: showing ? 'Show the edit' : 'Show original',
            selected: showing,
            onPressed: () => widget.onShowOriginalChanged(!showing),
            onLongPress: () {
              _holding = true;
              widget.onShowOriginalChanged(true);
            },
          ),
        ),
      ],
    );
  }
}
