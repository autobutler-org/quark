import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../settings/settings_row.dart';

/// The row in Settings › People that opens the printable household sheet
/// dialog (#5224).
///
/// Tapping the row fires [onPrint]; null disables it. Nothing is fetched or
/// printed here.
///
/// Key prefixes: `household_sheet_tile` on the row.
///
/// ```dart
/// HouseholdSheetTile(
///   onPrint: openHouseholdSheetDialog,
/// );
/// ```
class HouseholdSheetTile extends StatelessWidget {
  /// Creates the household sheet row.
  const HouseholdSheetTile({this.onPrint, super.key});

  /// Called when the admin taps the row to prepare a household sheet. Null
  /// disables the row.
  final VoidCallback? onPrint;

  @override
  Widget build(BuildContext context) {
    return SettingsRow(
      key: const ValueKey('household_sheet_tile'),
      leading: const Icon(QuarkIcons.print_outlined),
      title: const Text('Print household sheet'),
      subtitle: const Text(
        "One page to keep with your family's papers. No passwords or secrets "
        'are printed.',
      ),
      chevron: true,
      onTap: onPrint,
    );
  }
}
