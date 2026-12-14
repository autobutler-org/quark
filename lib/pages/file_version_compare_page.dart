import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A saved version of a file compared with what the file holds now (#2992):
/// a line diff for text, code, CSV and Quark documents, or the two side by
/// side for images and PDFs (#4715).
///
/// It is a drill-down pushed from the version history sheet and is read-only:
/// it holds the two sides' content, not a path, so nothing here can write to
/// the file.
class FileVersionComparePage extends StatelessWidget {
  /// Compares two texts through their [lines] diff.
  const FileVersionComparePage.text({
    required this.name,
    required this.versionLabel,
    required List<TextDiffLine> this.lines,
    super.key,
  }) : before = null,
       after = null;

  /// Shows [before], the version, next to [after], the file now.
  const FileVersionComparePage.sideBySide({
    required this.name,
    required this.versionLabel,
    required Widget this.before,
    required Widget this.after,
    super.key,
  }) : lines = null;

  /// What the side for the file as it is now is called.
  static const String nowLabel = 'Now';

  /// The file's name, in the app bar.
  final String name;

  /// What the saved version is called: its name or when it was saved.
  final String versionLabel;

  /// The line diff, for a text comparison; null side by side.
  final List<TextDiffLine>? lines;

  /// The version drawn, side by side; null for text.
  final Widget? before;

  /// The live file drawn, side by side; null for text.
  final Widget? after;

  @override
  Widget build(BuildContext context) {
    final lines = this.lines;
    return Scaffold(
      appBar: ChromeAppBar(title: Text('Compare · $name')),
      body: SafeArea(
        child: lines != null
            ? TextDiffView(
                lines: lines,
                beforeLabel: versionLabel,
                afterLabel: nowLabel,
              )
            : SideBySideCompare(
                beforeLabel: versionLabel,
                afterLabel: nowLabel,
                before: before!,
                after: after!,
              ),
      ),
    );
  }
}
