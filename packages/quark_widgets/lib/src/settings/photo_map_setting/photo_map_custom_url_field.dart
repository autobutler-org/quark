import 'package:material_ui/material_ui.dart';

import '../../models/photo_map_tile_source.dart';
import '../../theme/quark_tokens.dart';

/// The household tile server's URL template in a [PhotoMapSetting], with a
/// Save button that stays off until the text is a template a map can draw
/// from ([PhotoMapTileSource.isValidTemplate]) and differs from [value].
///
/// A part of `PhotoMapSetting`, tested through it. The text is its own until
/// saved; a new [value] from the caller replaces it.
///
/// Keys: `settings_photo_map_custom_url` on the field and
/// `settings_photo_map_custom_url_save` on the button.
class PhotoMapCustomUrlField extends StatefulWidget {
  /// Creates the field showing [value].
  const PhotoMapCustomUrlField({required this.value, this.onSaved, super.key});

  /// The template saved now, empty when none was given.
  final String value;

  /// Called with the trimmed template when Save is pressed or the field is
  /// submitted. Null disables both.
  final ValueChanged<String>? onSaved;

  @override
  State<PhotoMapCustomUrlField> createState() => PhotoMapCustomUrlFieldState();
}

/// The state of [PhotoMapCustomUrlField]: the text being typed.
class PhotoMapCustomUrlFieldState extends State<PhotoMapCustomUrlField> {
  late final TextEditingController _text = TextEditingController(
    text: widget.value,
  );

  @override
  void didUpdateWidget(PhotoMapCustomUrlField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _text.text = widget.value;
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _save() {
    final template = _text.text.trim();
    if (_canSave(template)) widget.onSaved!(template);
  }

  bool _canSave(String template) =>
      widget.onSaved != null &&
      template != widget.value &&
      PhotoMapTileSource.isValidTemplate(template);

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ListenableBuilder(
      listenable: _text,
      builder: (context, _) {
        final template = _text.text.trim();
        final invalid =
            template.isNotEmpty &&
            !PhotoMapTileSource.isValidTemplate(template);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('settings_photo_map_custom_url'),
                controller: _text,
                enabled: widget.onSaved != null,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _save(),
                decoration: InputDecoration(
                  labelText: 'Tile server address',
                  hintText: 'https://tiles.example/{z}/{x}/{y}.png',
                  helperText: invalid
                      ? null
                      : 'An http or https address with {z}, {x} and {y} in it',
                  helperMaxLines: 2,
                  errorText: invalid
                      ? 'Needs http or https, and {z}, {x} and {y}'
                      : null,
                  errorMaxLines: 2,
                ),
              ),
            ),
            SizedBox(width: tokens.spacingSm),
            Padding(
              padding: EdgeInsets.only(top: tokens.spacingSm),
              child: FilledButton.tonal(
                key: const ValueKey('settings_photo_map_custom_url_save'),
                onPressed: _canSave(template) ? _save : null,
                child: const Text('Save'),
              ),
            ),
          ],
        );
      },
    );
  }
}
