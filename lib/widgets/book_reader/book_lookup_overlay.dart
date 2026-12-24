import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_lookup_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Reader overlay wrapping [QuarkBookLookupSheet] with a tap-outside dismiss
/// barrier and [BookLookupController] state wiring (#4879).
///
/// Used by both `BookReaderBody` (EPUB/reflowable) and `PdfViewerPage` so both
/// readers present the exact same local dictionary card in the reader's own
/// colors without shifting the page behind it. Callers place this inside a
/// `Positioned.fill` when [BookLookupController.isOpen] is true so closing it
/// leaves no overlay widget in the parent `Stack`.
class BookLookupOverlay extends StatelessWidget {
  /// Creates a lookup sheet overlay driven by [controller].
  const BookLookupOverlay({
    required this.controller,
    this.style = BookReaderStyle.standard,
    this.onSearchInBook,
    this.onSearchWeb,
    this.onOpenSettings,
    super.key,
  });

  /// Coordinates lookup requests, language switching, and expansion state.
  final BookLookupController controller;

  /// Active reader typography and palette colors.
  final BookReaderStyle style;

  /// Called when the reader taps **Search in book** for the looked-up word.
  final ValueChanged<String>? onSearchInBook;

  /// Called when the reader taps **Search the web** for the looked-up word.
  final ValueChanged<String>? onSearchWeb;

  /// Called when an admin taps **Open Settings** from the missing-pack state.
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (!controller.isOpen) return const SizedBox.shrink();
        final res = controller.result;
        final query = controller.query;
        final error = controller.error;
        final searchTerm = (res != null && res.word.isNotEmpty)
            ? res.word
            : query;
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                key: const ValueKey('book_lookup_barrier'),
                behavior: HitTestBehavior.opaque,
                onTap: controller.close,
              ),
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: MediaQuery.withNoTextScaling(
                child: QuarkBookLookupSheet(
                  query: query,
                  word: res?.word ?? '',
                  matchedFrom: res?.matchedFrom,
                  ipa: res?.ipa,
                  entries: res?.entries ?? const [],
                  attribution: res?.attribution,
                  languages: controller.languageOptions,
                  activeLanguageCode: controller.activeLang,
                  languageName: controller.activeLanguageName,
                  isLoading: controller.showSpinner,
                  packMissing: res?.packMissing ?? false,
                  missingPackInstructions: controller.missingPackInstructions,
                  notFound: res != null && !res.packMissing && !res.found,
                  error: error == null
                      ? null
                      : Errors.bookLookup(error, word: query),
                  expanded: controller.expanded,
                  style: style,
                  onClose: controller.close,
                  onToggleExpanded: controller.toggleExpanded,
                  onSelectLanguage: (lang) =>
                      unawaited(controller.selectLanguage(lang)),
                  onSearchInBook: onSearchInBook == null
                      ? null
                      : () {
                          controller.close();
                          onSearchInBook!(searchTerm);
                        },
                  onSearchWeb: onSearchWeb == null
                      ? null
                      : () => onSearchWeb!(searchTerm),
                  onOpenSettings:
                      controller.isAdminUser && onOpenSettings != null
                      ? () {
                          controller.close();
                          onOpenSettings!();
                        }
                      : null,
                  onRetry: () => unawaited(controller.retry()),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
