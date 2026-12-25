import 'package:material_ui/material_ui.dart';
import 'package:quark/models/document_save.dart';
import 'package:quark/widgets/document_editor/document_status_item.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The status bar's save state (#5389), or "Read-only" for a document that is
/// only being read and has nothing left to save.
///
/// A save that did not land is announced by screen readers as it happens and
/// says why on hover. The everyday states are not announced, since auto-save
/// passes through them every few seconds.
///
/// Keys: `document_save_status`.
class DocumentSaveStatusItem extends StatelessWidget {
  final bool isReadOnly;
  final DocumentSaveStatus status;

  /// Why the last save did not land. Null when it did.
  final String? problem;

  const DocumentSaveStatusItem({
    required this.isReadOnly,
    required this.status,
    this.problem,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final muted = tokens.mutedForeground;
    final (icon, label, color) = switch (status) {
      DocumentSaveStatus.saved when isReadOnly => (
        QuarkIcons.visibility,
        'Read-only',
        muted,
      ),
      DocumentSaveStatus.saved => (
        QuarkIcons.check_circle_outline,
        status.label,
        tokens.success,
      ),
      DocumentSaveStatus.saving => (
        QuarkIcons.cloud_sync_outlined,
        status.label,
        muted,
      ),
      DocumentSaveStatus.unsaved => (
        QuarkIcons.circle,
        status.label,
        tokens.warning,
      ),
      DocumentSaveStatus.waiting => (
        QuarkIcons.cloud_off_outlined,
        status.label,
        tokens.warning,
      ),
      DocumentSaveStatus.failed => (
        QuarkIcons.error_outline,
        status.label,
        tokens.error,
      ),
      DocumentSaveStatus.changed || DocumentSaveStatus.missing => (
        QuarkIcons.warning_amber,
        status.label,
        tokens.warning,
      ),
    };
    final item = DocumentStatusItem(icon: icon, label: label, color: color);
    final problem = this.problem;
    return Semantics(
      key: const ValueKey('document_save_status'),
      container: true,
      liveRegion: status.isProblem,
      child: problem == null ? item : Tooltip(message: problem, child: item),
    );
  }
}
