import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';

/// A saved version of a Quark document shown read-only (#4715): [body], one
/// of the version views, under an app bar titled with the file's [name].
///
/// It is a drill-down pushed from the version history sheet. The bar has no
/// actions: the version is held in memory with no path behind it, so there
/// is nothing to save, download or edit.
class FileVersionPreviewPage extends StatelessWidget {
  /// Shows [body] for a version of the file called [name].
  const FileVersionPreviewPage({
    required this.name,
    required this.body,
    super.key,
  });

  /// The file's name, in the app bar.
  final String name;

  /// The read-only view of the version.
  final Widget body;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: ChromeAppBar(title: Text(name)),
    body: SafeArea(child: body),
  );
}
