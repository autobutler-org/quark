import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/models/transcode_format.dart';
import 'package:quark/router.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/widgets/video_viewer/transcode_dialog_host.dart';

/// Queues a conversion of [relPath] — [FilesService.transcodeVideo].
typedef TranscodeVideoFn =
    Future<int> Function(
      String relPath, {
      String? serial,
      required String format,
    });

/// Lists the formats [relPath] converts to —
/// [FilesService.listTranscodeFormats].
typedef LoadTranscodeFormatsFn =
    Future<List<TranscodeFormat>> Function(String relPath, {String? serial});

/// Converts the video at [relPath] on the device [serial]: asks for one of the
/// formats its streams fit in the [TranscodeDialogHost], queues the job, and
/// says so in a snack bar whose View opens the Jobs page. A refusal shows as a snack bar
/// too. The video viewer and the Files menu both run this.
///
/// [loadFormats] and [transcode] default to the real calls and are injectable
/// so a test can fake them.
Future<void> convertVideo(
  BuildContext context, {
  required String relPath,
  String? serial,
  LoadTranscodeFormatsFn loadFormats = FilesService.listTranscodeFormats,
  TranscodeVideoFn transcode = FilesService.transcodeVideo,
}) async {
  final extension = fileExtension(relPath.split('/').last);
  final format = await TranscodeDialogHost.show(
    context,
    loadFormats: () => loadFormats(relPath, serial: serial),
    sourceFormat: extension.length < 2 ? null : extension.substring(1),
  );
  if (format == null || !context.mounted) return;
  try {
    await transcode(relPath, serial: serial, format: format);
    if (!context.mounted) return;
    showMessage(
      context,
      'Conversion started',
      action: SnackBarAction(
        label: 'View',
        onPressed: () {
          if (!context.mounted) return;
          context.go(AppRoutes.settingsTab(SettingsTab.jobs));
        },
      ),
    );
  } catch (e) {
    if (!context.mounted) return;
    showMessage(context, Errors.transcode(e));
  }
}
