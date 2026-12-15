import 'package:material_ui/material_ui.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Shows [NewFileDialog] and returns the chosen filename (with extension), or
/// null if the user cancelled. Document (`.qdoc`) is offered only when the
/// account holds [AppId.docs], and Spreadsheet (`.qsheet`) only when it holds
/// [AppId.sheets] (#4119).
///
/// The dialog body lives in `quark_widgets`; popping the route is the app's
/// job, which is all this wrapper does.
///
/// ```dart
/// final name = await showNewFileDialog(context);
/// if (name != null) { /* create the file */ }
/// ```
Future<String?> showNewFileDialog(BuildContext context) {
  final settings = AppSettings.instance;
  final types = [
    for (final type in kNewFileTypes)
      if (switch (type.extension) {
        '.qdoc' => settings.hasApp(AppId.docs),
        '.qsheet' => settings.hasApp(AppId.sheets),
        _ => true,
      })
        type,
  ];
  return showDialog<String>(
    context: context,
    builder: (ctx) => NewFileDialog(
      types: types,
      onCreate: (name) => Navigator.of(ctx).pop(name),
      onCancel: () => Navigator.of(ctx).pop(),
    ),
  );
}
