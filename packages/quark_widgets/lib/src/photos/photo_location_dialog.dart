import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// Corrects where one photo or a selection was taken: a field for the
/// latitude and longitude, and buttons to save that position, remove the
/// location, or revert to the location in the file.
///
/// The position is typed as decimal degrees, "48.8584, 2.2945". Save stays
/// off until the field holds a position a map can place: a latitude within
/// ±90 and a longitude within ±180, not 0,0. No place name is looked up, so
/// a location is a pin, not an address.
///
/// It does not close itself. [onSet], [onRemove] and [onRevert] go out, and
/// the caller pops the dialog once the change has landed. While it is on its
/// way the caller passes [isSubmitting], and a refusal comes back as
/// [error], composed by the caller. [onRemove] and [onRevert] are optional:
/// null leaves the button out, for a photo with no location to remove or
/// none set by hand to revert.
///
/// The typed text is [State] because it is the form's own input, thrown
/// away when the dialog closes.
///
/// Key prefixes: `photo_location_dialog_field`, `photo_location_dialog_save`,
/// `photo_location_dialog_remove`, `photo_location_dialog_revert`, and
/// `photo_location_dialog_cancel`.
///
/// ```dart
/// showDialog<void>(
///   context: context,
///   builder: (ctx) => PhotoLocationDialog(
///     title: 'Location',
///     latitude: exif.latitude,
///     longitude: exif.longitude,
///     isSubmitting: controller.isSubmitting,
///     onSet: (p) => save(p.latitude, p.longitude),
///     onRemove: remove,
///     onRevert: metadata.locationOverridden ? revert : null,
///     onCancel: () => Navigator.of(ctx).pop(),
///   ),
/// );
/// ```
class PhotoLocationDialog extends StatefulWidget {
  /// Creates the dialog titled [title], its field showing [latitude] and
  /// [longitude] when both are given.
  const PhotoLocationDialog({
    required this.title,
    required this.onSet,
    required this.onCancel,
    this.latitude,
    this.longitude,
    this.onRemove,
    this.onRevert,
    this.isSubmitting = false,
    this.error,
    super.key,
  });

  /// What the dialog is for, such as "Location" or "Location of 3 photos".
  final String title;

  /// The position the field starts with, null for an empty field.
  final double? latitude;

  /// The longitude the field starts with, used only with [latitude].
  final double? longitude;

  /// Called with the typed position when Save is tapped or the keyboard's
  /// done key is pressed. Only ever called with a position [parse] accepts.
  final ValueChanged<({double latitude, double longitude})> onSet;

  /// Removes the location. Null leaves the button out.
  final VoidCallback? onRemove;

  /// Drops the location set by hand, so the file's own applies again. Null
  /// leaves the button out.
  final VoidCallback? onRevert;

  /// Called when Cancel is tapped.
  final VoidCallback onCancel;

  /// Whether a change is on its way. Disables every button.
  final bool isSubmitting;

  /// Why the last change was refused, composed by the caller. Shown under
  /// the field.
  final String? error;

  /// The position in [text], two decimal numbers separated by a comma or
  /// spaces, or null when it is not one a map can place: a latitude outside
  /// ±90, a longitude outside ±180, or 0,0.
  static ({double latitude, double longitude})? parse(String text) {
    final parts = text
        .trim()
        .split(RegExp(r'[\s,]+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.length != 2) return null;
    final latitude = double.tryParse(parts[0]);
    final longitude = double.tryParse(parts[1]);
    if (latitude == null || longitude == null) return null;
    if (!latitude.isFinite || !longitude.isFinite) return null;
    if (latitude.abs() > 90 || longitude.abs() > 180) return null;
    if (latitude == 0 && longitude == 0) return null;
    return (latitude: latitude, longitude: longitude);
  }

  @override
  State<PhotoLocationDialog> createState() => _PhotoLocationDialogState();
}

class _PhotoLocationDialogState extends State<PhotoLocationDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.latitude != null && widget.longitude != null
        ? '${widget.latitude}, ${widget.longitude}'
        : '',
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  ({double latitude, double longitude})? get _position =>
      PhotoLocationDialog.parse(_controller.text);

  void _save() {
    final position = _position;
    if (!widget.isSubmitting && position != null) widget.onSet(position);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final busy = widget.isSubmitting;

    return AlertDialog(
      // A long refusal on a small phone scrolls rather than overflowing.
      scrollable: true,
      title: Text(widget.title),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('photo_location_dialog_field'),
              controller: _controller,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                signed: true,
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Latitude, longitude',
                hintText: '48.8584, 2.2945',
                border: OutlineInputBorder(),
              ),
              textInputAction: TextInputAction.done,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _save(),
            ),
            if (error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(error, style: TextStyle(color: tokens.error)),
            ],
          ],
        ),
      ),
      actions: [
        if (widget.onRemove case final onRemove?)
          TextButton(
            key: const ValueKey('photo_location_dialog_remove'),
            onPressed: busy ? null : onRemove,
            child: const Text('Remove location'),
          ),
        if (widget.onRevert case final onRevert?)
          TextButton(
            key: const ValueKey('photo_location_dialog_revert'),
            onPressed: busy ? null : onRevert,
            child: const Text('Revert to original'),
          ),
        TextButton(
          key: const ValueKey('photo_location_dialog_cancel'),
          onPressed: busy ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('photo_location_dialog_save'),
          onPressed: !busy && _position != null ? _save : null,
          child: busy ? const QuarkLoader(size: 20) : const Text('Save'),
        ),
      ],
    );
  }
}
