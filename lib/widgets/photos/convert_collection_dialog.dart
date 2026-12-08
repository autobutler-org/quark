import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Confirms turning a rule-based collection into a normal album (#3570),
/// which keeps the photos it shows now and stops following its rules. Pops
/// with true to convert.
///
/// Keys: `convert_collection_confirm` and `convert_collection_cancel`.
class ConvertCollectionDialog extends StatelessWidget {
  /// Creates the confirmation for the collection named [name].
  const ConvertCollectionDialog({required this.name, super.key});

  /// Shows the dialog and answers whether the user confirmed.
  static Future<bool> show(BuildContext context, {required String name}) =>
      showDialog<bool>(
        context: context,
        builder: (_) => ConvertCollectionDialog(name: name),
      ).then((confirmed) => confirmed ?? false);

  /// The collection's name.
  final String name;

  @override
  Widget build(BuildContext context) {
    return ConfirmDeleteDialog(
      title: 'Convert to album?',
      body:
          '"$name" keeps the photos it shows now and stops following its '
          'rules. New photos that match are not added. No file is moved.',
      keyPrefix: 'convert_collection',
      confirmLabel: 'Convert',
      destructive: false,
      onConfirm: () => Navigator.of(context).pop(true),
      onCancel: () => Navigator.of(context).pop(false),
    );
  }
}
