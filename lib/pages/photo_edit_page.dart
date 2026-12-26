import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_adjust_controller.dart';
import 'package:quark/controllers/photo_geometry_controller.dart';
import 'package:quark/controllers/photo_markup_controller.dart';
import 'package:quark/controllers/photo_retouch_controller.dart';
import 'package:quark/controllers/raw_develop_controller.dart';
import 'package:quark/models/photo_edit_tool.dart';
import 'package:quark/pages/photo_adjust_page.dart';
import 'package:quark/pages/photo_geometry_page.dart';
import 'package:quark/pages/photo_markup_page.dart';
import 'package:quark/pages/photo_retouch_page.dart';
import 'package:quark/pages/raw_develop_page.dart';
import 'package:quark/utils/photo_edit_dialogs.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The photo editor (#5492): every editing tool behind one door, with a row
/// of tabs between the picture and the open tool's controls, as the video
/// editor has. The tabs are [tools], in order, and it opens on the first.
///
/// Each tool saves its own kind of edit, so one tool's changes are saved or
/// discarded before another opens: picking a tab with changes pending asks
/// "Discard your changes?" first, and a tab does nothing while a save is
/// running.
///
/// It is a drill-down from the photo viewer, pushed over it. It pops with
/// the path of the file that holds the edit, or null when nothing was saved
/// as a new picture.
///
/// Key prefix: `photo_edit_tab_<tool>` on each tab's label.
class PhotoEditPage extends StatefulWidget {
  /// Opens the editor on the photo at [relPath].
  const PhotoEditPage({
    required this.relPath,
    required this.tools,
    this.serial,
    this.initialLensProfile,
    super.key,
  });

  /// The photo's path on its drive.
  final String relPath;

  /// The drive's serial, null for the internal one.
  final String? serial;

  /// The tabs to offer, in order. Must not be empty.
  final List<PhotoEditTool> tools;

  /// Pre-resolved lensfun profile from metadata when already loaded (#4510),
  /// handed to the Straighten tool.
  final PhotoLensProfile? initialLensProfile;

  @override
  State<PhotoEditPage> createState() => _PhotoEditPageState();
}

typedef _OpenTool = ({
  PhotoEditTool tool,
  Widget Function(Widget tabs) page,
  bool Function() hasChanges,
  bool Function() isSaving,
});

class _PhotoEditPageState extends State<PhotoEditPage> {
  late _OpenTool _open = _openTool(widget.tools.first);

  _OpenTool _openTool(PhotoEditTool tool) {
    final relPath = widget.relPath;
    final serial = widget.serial;
    final key = ValueKey(tool);
    switch (tool) {
      case PhotoEditTool.develop:
        final controller = RawDevelopController(
          relPath: relPath,
          serial: serial,
        );
        return (
          tool: tool,
          page: (tabs) => RawDevelopPage(
            key: key,
            relPath: relPath,
            serial: serial,
            controller: controller,
            toolTabs: tabs,
          ),
          hasChanges: () => controller.hasUnsavedChanges,
          isSaving: () => controller.isSaving,
        );
      case PhotoEditTool.adjust:
        final controller = PhotoAdjustController(
          relPath: relPath,
          serial: serial,
        );
        return (
          tool: tool,
          page: (tabs) => PhotoAdjustPage(
            key: key,
            relPath: relPath,
            serial: serial,
            controller: controller,
            toolTabs: tabs,
          ),
          hasChanges: () => controller.hasChanges,
          isSaving: () => controller.isSaving,
        );
      case PhotoEditTool.straighten:
        final controller = PhotoGeometryController(
          relPath: relPath,
          serial: serial,
          initialLensProfile: widget.initialLensProfile,
        );
        return (
          tool: tool,
          page: (tabs) => PhotoGeometryPage(
            key: key,
            relPath: relPath,
            serial: serial,
            controller: controller,
            toolTabs: tabs,
          ),
          hasChanges: () => controller.hasChanges,
          isSaving: () => controller.isSaving,
        );
      case PhotoEditTool.retouch:
        final controller = PhotoRetouchController(
          relPath: relPath,
          serial: serial,
        );
        return (
          tool: tool,
          page: (tabs) => PhotoRetouchPage(
            key: key,
            relPath: relPath,
            serial: serial,
            controller: controller,
            toolTabs: tabs,
          ),
          hasChanges: () => controller.hasChanges,
          isSaving: () => controller.isSaving,
        );
      case PhotoEditTool.markup:
        final controller = PhotoMarkupController(
          relPath: relPath,
          serial: serial,
        );
        return (
          tool: tool,
          page: (tabs) => PhotoMarkupPage(
            key: key,
            relPath: relPath,
            serial: serial,
            controller: controller,
            toolTabs: tabs,
          ),
          hasChanges: () => controller.hasChanges,
          isSaving: () => controller.isSaving,
        );
    }
  }

  Future<void> _select(PhotoEditTool tool) async {
    if (tool == _open.tool || _open.isSaving()) return;
    if (_open.hasChanges() && !await confirmDiscardPhotoEdit(context)) return;
    if (!mounted) return;
    setState(() => _open = _openTool(tool));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return _open.page(
      Padding(
        padding: EdgeInsets.fromLTRB(
          tokens.spacingMd,
          tokens.spacingSm,
          tokens.spacingMd,
          0,
        ),
        child: QuarkSegmentedChoice<PhotoEditTool>(
          segments: [
            for (final tool in widget.tools)
              ButtonSegment(
                value: tool,
                label: Text(
                  tool.label,
                  key: ValueKey('photo_edit_tab_${tool.name}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          selected: _open.tool,
          onChanged: _select,
        ),
      ),
    );
  }
}
