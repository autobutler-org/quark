import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/file_versions/version_compare_image.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A saved version of a file compared with what the file holds now (#2992):
/// a line diff for text, code and CSV, or the two images side by side.
///
/// It is a drill-down pushed from the version history sheet and is read-only:
/// it holds bytes, not a path, so nothing here can write to the file.
class FileVersionComparePage extends StatelessWidget {
  /// Compares two texts through their [lines] diff.
  const FileVersionComparePage.text({
    required this.name,
    required this.versionLabel,
    required List<TextDiffLine> this.lines,
    super.key,
  }) : before = null,
       after = null,
       isSvg = false;

  /// Compares two images, [before] the version and [after] the file now.
  const FileVersionComparePage.images({
    required this.name,
    required this.versionLabel,
    required Uint8List this.before,
    required Uint8List this.after,
    this.isSvg = false,
    super.key,
  }) : lines = null;

  /// What the side for the file as it is now is called.
  static const String nowLabel = 'Now';

  /// The file's name, in the app bar.
  final String name;

  /// What the saved version is called: its name or when it was saved.
  final String versionLabel;

  /// The line diff, for a text comparison; null for images.
  final List<TextDiffLine>? lines;

  /// The version's bytes, for an image comparison; null for text.
  final Uint8List? before;

  /// The live file's bytes, for an image comparison; null for text.
  final Uint8List? after;

  /// Whether the images are SVG markup.
  final bool isSvg;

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
                before: VersionCompareImage(bytes: before!, isSvg: isSvg),
                after: VersionCompareImage(bytes: after!, isSvg: isSvg),
              ),
      ),
    );
  }
}
