import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:quark/models/document_save.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/document_editor/document_editor_toolbar.dart';
import 'package:quark/widgets/document_editor/document_find_bar.dart';
import 'package:quark/widgets/document_editor/document_format_bar.dart';
import 'package:quark/widgets/document_editor/document_page_frame.dart';
import 'package:quark/widgets/document_editor/document_status_bar.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Everything under the document editor's app bar: the load state, or the
/// page and its bars laid out by [QuarkDocumentLayout] — the toolbar, find
/// bar, page card and status bar on a wide screen, and on a phone the page
/// edge to edge with the format bar over the keyboard (#4228).
class DocumentEditorBody extends StatelessWidget {
  final bool loading;

  /// The thrown object, not its message — the render decides whether it means
  /// "your Quark is unreachable" or "the request failed" (#1637).
  final Object? error;
  final VoidCallback onRetry;

  final QuillController controller;
  final FocusNode editorFocus;
  final ScrollController scrollController;

  /// Read-only / edit mode (#939) — the toolbar is edit-only.
  final bool isReadOnly;
  final bool showFindBar;
  final VoidCallback onToggleFindBar;
  final QuillToolbarColorPickerOnPressedCallback onPickBackgroundColor;

  /// Page brightness, chosen independently of the global theme toggle (#938).
  final bool darkPage;
  final VoidCallback onToggleDarkPage;
  final VoidCallback onEditorTap;
  final DocumentEditorKeyHandler onEditorKey;

  /// Leaves edit mode, from the phone's format bar.
  final VoidCallback onDone;

  final ValueListenable<int> wordCount;

  /// Where the document's edits stand, for the status bar.
  final DocumentSaveStatus saveStatus;

  /// Why the last save did not land. Null when it did.
  final String? saveProblem;

  const DocumentEditorBody({
    required this.loading,
    required this.error,
    required this.onRetry,
    required this.controller,
    required this.editorFocus,
    required this.scrollController,
    required this.isReadOnly,
    required this.showFindBar,
    required this.onToggleFindBar,
    required this.onPickBackgroundColor,
    required this.darkPage,
    required this.onToggleDarkPage,
    required this.onEditorTap,
    required this.onEditorKey,
    required this.onDone,
    required this.wordCount,
    required this.saveStatus,
    this.saveProblem,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Center(child: QuarkLoader());
    }

    final error = this.error;
    if (error != null) {
      if (isQuarkUnreachableError(error)) {
        return QuarkDisconnectedView(
          hostAddress: AppSettings.instance.activeHost,
          onRetry: onRetry,
        );
      }
      return EmptyStateWidget(
        icon: QuarkIcons.error_outline,
        headline: Errors.message(error, 'load the document'),
        action: FilledButton(onPressed: onRetry, child: const Text('Retry')),
      );
    }

    return ValueListenableBuilder<QuarkThemeColor>(
      valueListenable: AppSettings.instance.themeColor,
      builder: (context, themeColor, _) {
        final pageCs = DocumentPageFrame.pageScheme(
          darkPage: darkPage,
          themeColor: themeColor,
        );
        return QuarkDocumentLayout(
          pageColor: pageCs.surface,
          pageBorderColor: pageCs.outline,
          toolbar: isReadOnly
              ? null
              : DocumentEditorToolbar(
                  controller: controller,
                  onPickBackgroundColor: onPickBackgroundColor,
                ),
          // Find works in view mode too — the toolbars are edit-only, the
          // find bar is not.
          findBar: showFindBar
              ? DocumentFindBar(
                  controller: controller,
                  onClose: onToggleFindBar,
                )
              : null,
          statusBar: ValueListenableBuilder<int>(
            valueListenable: wordCount,
            builder: (context, count, _) => DocumentStatusBar(
              darkPage: darkPage,
              onToggleDarkPage: onToggleDarkPage,
              wordCount: count,
              isReadOnly: isReadOnly,
              saveStatus: saveStatus,
              saveProblem: saveProblem,
            ),
          ),
          formatBar: isReadOnly
              ? null
              : DocumentFormatBar(controller: controller, onDone: onDone),
          page: DocumentPageFrame(
            controller: controller,
            editorFocus: editorFocus,
            scrollController: scrollController,
            darkPage: darkPage,
            themeColor: themeColor,
            isReadOnly: isReadOnly,
            onTap: onEditorTap,
            onKeyPressed: onEditorKey,
          ),
        );
      },
    );
  }
}
