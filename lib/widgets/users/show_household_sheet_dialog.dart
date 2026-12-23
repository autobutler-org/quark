import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/users/household_sheet_dialog_host.dart';

/// Opens [HouseholdSheetDialogHost] from Settings › People (#5224): prepares
/// and prints a one-page household sheet on the device. Completes when the
/// dialog closes.
Future<void> showHouseholdSheetDialog(
  BuildContext context, {
  required List<String> adminUsernames,
  VoidCallback? onNameSecondAdult,
}) => showDialog<void>(
  context: context,
  builder: (_) => HouseholdSheetDialogHost(
    adminUsernames: adminUsernames,
    onNameSecondAdult: onNameSecondAdult,
  ),
);
