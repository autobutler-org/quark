import 'package:material_ui/material_ui.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/chat_poll_export.dart';

/// Asks how to export a poll's results (#3894): a format, and then where it
/// goes, Download or Save to Quark. When the account has [AppId.files] (or
/// [allowSaveToQuark] overrides it), Save to Quark is offered with a line
/// saying a copy saved to the Quark is not end-to-end encrypted; without
/// `files`, only Download stays (#4119).
///
/// Null means nothing is exported: Cancel, or a tap outside the dialog.
/// Keys: `poll_export_dialog_format_<format>`, `poll_export_dialog_download`,
/// `poll_export_dialog_quark`, `poll_export_dialog_cancel`.
Future<(ChatPollExportFormat, ChatPollExportDestination)?> showChatPollExport(
  BuildContext context, {
  bool? allowSaveToQuark,
}) {
  var format = ChatPollExportFormat.csv;
  return showDialog(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => ListenableBuilder(
        listenable: AppSettings.instance.apps,
        builder: (context, _) {
          final canSaveToQuark =
              allowSaveToQuark ?? AppSettings.instance.hasApp(AppId.files);
          return AlertDialog(
            title: const Text('Export results'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SegmentedButton<ChatPollExportFormat>(
                  showSelectedIcon: false,
                  segments: [
                    for (final f in ChatPollExportFormat.values)
                      ButtonSegment(
                        value: f,
                        label: Text(
                          f.label,
                          key: ValueKey('poll_export_dialog_format_${f.name}'),
                        ),
                      ),
                  ],
                  selected: {format},
                  onSelectionChanged: (picked) =>
                      setState(() => format = picked.single),
                ),
                if (canSaveToQuark) ...const [
                  SizedBox(height: 16),
                  Text(
                    'A copy saved to your Quark is not end-to-end encrypted.',
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                key: const ValueKey('poll_export_dialog_cancel'),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              ),
              for (final (key, label, destination) in [
                if (canSaveToQuark)
                  (
                    'poll_export_dialog_quark',
                    'Save to Quark',
                    ChatPollExportDestination.quark,
                  ),
                (
                  'poll_export_dialog_download',
                  'Download',
                  ChatPollExportDestination.download,
                ),
              ])
                TextButton(
                  key: ValueKey(key),
                  onPressed: () =>
                      Navigator.of(context).pop((format, destination)),
                  child: Text(label),
                ),
            ],
          );
        },
      ),
    ),
  );
}
