import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Two versions of a file compared (#2992, #3155) — either a saved version
/// against what the file holds now, or two saved versions against each other:
/// a line diff for text, code, CSV, Quark and office documents, or the two
/// side by side for images, SVG and PDFs (#4715).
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
    this.afterLabel = nowLabel,
    super.key,
  }) : before = null,
       after = null;

  /// Shows [before], the earlier version, next to [after], the later version
  /// or the file now.
  const FileVersionComparePage.sideBySide({
    required this.name,
    required this.versionLabel,
    required Widget this.before,
    required Widget this.after,
    this.afterLabel = nowLabel,
    super.key,
  }) : lines = null;

  /// What the side for the file as it is now is called.
  static const String nowLabel = 'Now';

  /// The file's name, in the app bar.
  final String name;

  /// What the earlier side is called: its name or when it was saved.
  final String versionLabel;

  /// What the later side is called: [nowLabel] for the live file, or the
  /// second saved version's name and time.
  final String afterLabel;

  /// The line diff, for a text comparison; null side by side.
  final List<TextDiffLine>? lines;

  /// The earlier side drawn, side by side; null for text.
  final Widget? before;

  /// The later side drawn, side by side; null for text.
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
                afterLabel: afterLabel,
              )
            : SideBySideCompare(
                beforeLabel: versionLabel,
                afterLabel: afterLabel,
                before: before!,
                after: after!,
              ),
      ),
    );
  }
}
