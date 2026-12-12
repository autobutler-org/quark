import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';

/// Sets home by hand, for the trips view (#4187): a latitude, a longitude
/// and how far from it still counts as home, in kilometers. Save stays off
/// until the latitude is within ±90, the longitude within ±180 and the
/// radius above 0 and at most [maxRadiusKm].
///
/// Holds only its text fields: the values start from [initialLat],
/// [initialLon] and [initialRadiusKm], and go out through [onSave].
///
/// Key prefixes: `trip_home_lat`, `trip_home_lon` and `trip_home_radius` on
/// the fields, `trip_home_cancel` and `trip_home_save` on the buttons.
///
/// ```dart
/// TripHomeDialog(
///   initialLat: 55.95,
///   initialLon: -3.19,
///   onSave: (lat, lon, radiusKm) => Navigator.of(context).pop((lat, lon, radiusKm)),
///   onCancel: () => Navigator.of(context).pop(),
/// );
/// ```
class TripHomeDialog extends StatefulWidget {
  /// Creates the dialog.
  const TripHomeDialog({
    required this.onSave,
    required this.onCancel,
    this.initialLat,
    this.initialLon,
    this.initialRadiusKm = 50,
    this.maxRadiusKm = 2000,
    super.key,
  });

  /// Called with the latitude, longitude and radius on save.
  final void Function(double lat, double lon, double radiusKm) onSave;

  /// Called on cancel.
  final VoidCallback onCancel;

  /// What the latitude field starts with; null leaves it empty.
  final double? initialLat;

  /// What the longitude field starts with; null leaves it empty.
  final double? initialLon;

  /// What the radius field starts with.
  final double initialRadiusKm;

  /// The largest radius Save accepts.
  final double maxRadiusKm;

  @override
  State<TripHomeDialog> createState() => _TripHomeDialogState();
}

class _TripHomeDialogState extends State<TripHomeDialog> {
  late final _lat = TextEditingController(
    text: widget.initialLat?.toString() ?? '',
  );
  late final _lon = TextEditingController(
    text: widget.initialLon?.toString() ?? '',
  );
  late final _radius = TextEditingController(
    text: widget.initialRadiusKm.round().toString(),
  );

  @override
  void dispose() {
    _lat.dispose();
    _lon.dispose();
    _radius.dispose();
    super.dispose();
  }

  double? _read(TextEditingController c, double min, double max) {
    final value = double.tryParse(c.text.trim());
    return value != null && value >= min && value <= max ? value : null;
  }

  double? get _latValue => _read(_lat, -90, 90);
  double? get _lonValue => _read(_lon, -180, 180);
  double? get _radiusValue {
    final value = _read(_radius, 0, widget.maxRadiusKm);
    return value == 0 ? null : value;
  }

  void _save() {
    final lat = _latValue, lon = _lonValue, radius = _radiusValue;
    if (lat != null && lon != null && radius != null) {
      widget.onSave(lat, lon, radius);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final canSave =
        _latValue != null && _lonValue != null && _radiusValue != null;
    return AlertDialog(
      scrollable: true,
      title: const Text('Where is home?'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (key, controller, label, helper) in [
              ('trip_home_lat', _lat, 'Latitude', 'From -90 to 90'),
              ('trip_home_lon', _lon, 'Longitude', 'From -180 to 180'),
              (
                'trip_home_radius',
                _radius,
                'Home radius (km)',
                'Photos further than this are away from home',
              ),
            ])
              Padding(
                padding: EdgeInsets.only(bottom: tokens.spacingSm),
                child: TextField(
                  key: ValueKey(key),
                  controller: controller,
                  keyboardType: const TextInputType.numberWithOptions(
                    signed: true,
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: label,
                    helperText: helper,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _save(),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('trip_home_cancel'),
          onPressed: widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('trip_home_save'),
          onPressed: canSave ? _save : null,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
