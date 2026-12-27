import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';

/// Builds the preview image for a single 1-based [pageNumber].
typedef BookPageThumbnailBuilder =
    Widget Function(BuildContext context, int pageNumber);

/// A grid of page thumbnails with a **Go to page** field for jumping around a
/// fixed-page book such as a PDF (#4905).
///
/// The current page ([currentPage], counted from 1) is outlined and tinted in
/// the theme's primary color and announced as "where you are now". Tapping any
/// tile calls [onSelectPage] with its 1-based page number. Typing a number from
/// 1 to [pageCount] and pressing Enter or **Go** calls [onGoToPage]; anything
/// outside that range shows an inline validation hint instead of navigating.
///
/// Thumbnails are built lazily through [thumbnailBuilder] so long documents
/// render only the tiles on screen. Nothing animates, so no reduced-motion
/// handling is required.
///
/// Key prefixes: `book_go_to_page_field` on the input, `book_go_to_page_submit`
/// on the **Go** button, `book_go_to_page_error` on the validation message,
/// `book_page_thumbnails_grid` on the grid, `book_page_thumbnail_<n>` on each
/// 1-based page tile, and `book_page_thumbnails_empty` when [pageCount] is 0.
///
/// ```dart
/// QuarkBookPageThumbnails(
///   pageCount: 24,
///   currentPage: 3,
///   thumbnailBuilder: (context, pageNumber) => Placeholder(),
///   onSelectPage: controller.goToPage,
///   onGoToPage: controller.goToPage,
/// );
/// ```
class QuarkBookPageThumbnails extends StatefulWidget {
  /// Creates the page thumbnails grid and Go to page controls.
  const QuarkBookPageThumbnails({
    required this.pageCount,
    required this.currentPage,
    required this.thumbnailBuilder,
    required this.onSelectPage,
    required this.onGoToPage,
    super.key,
  }) : assert(pageCount >= 0, 'pageCount cannot be negative');

  /// Total number of pages in the book.
  final int pageCount;

  /// One-based page number currently being read.
  final int currentPage;

  /// Builds the thumbnail preview for a 1-based page number.
  final BookPageThumbnailBuilder thumbnailBuilder;

  /// Called with the 1-based page number when a thumbnail tile is tapped.
  final ValueChanged<int> onSelectPage;

  /// Called with a validated 1-based page number when Go to page is submitted.
  final ValueChanged<int> onGoToPage;

  @override
  State<QuarkBookPageThumbnails> createState() =>
      _QuarkBookPageThumbnailsState();
}

class _QuarkBookPageThumbnailsState extends State<QuarkBookPageThumbnails> {
  final TextEditingController _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final maxPage = widget.pageCount;
    if (maxPage <= 0) return;
    final raw = _controller.text.trim();
    final parsed = int.tryParse(raw);
    if (parsed == null || parsed < 1 || parsed > maxPage) {
      setState(() => _error = 'Enter a page between 1 and $maxPage.');
      return;
    }
    setState(() => _error = null);
    _controller.clear();
    widget.onGoToPage(parsed);
  }

  void _onChanged(String _) {
    if (_error != null) setState(() => _error = null);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    if (widget.pageCount <= 0) {
      return Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Text(
          'No pages to show.',
          key: const ValueKey('book_page_thumbnails_empty'),
          style: theme.textTheme.bodyLarge?.copyWith(
            color: tokens.secondaryForeground,
          ),
        ),
      );
    }

    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(tokens.radiusMd),
      borderSide: BorderSide(color: tokens.outline),
    );
    final focusedBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(tokens.radiusMd),
      borderSide: BorderSide(color: tokens.primary, width: 2),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spacingMd,
            tokens.spacingSm,
            tokens.spacingMd,
            tokens.spacingSm,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                spacing: tokens.spacingSm,
                children: [
                  Expanded(
                    child: Semantics(
                      label: 'Go to page',
                      child: TextField(
                        key: const ValueKey('book_go_to_page_field'),
                        controller: _controller,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.go,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        onChanged: _onChanged,
                        onSubmitted: (_) => _submit(),
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: tokens.foreground,
                        ),
                        decoration: InputDecoration(
                          hintText: 'Go to page (1–${widget.pageCount})',
                          hintStyle: theme.textTheme.bodyMedium?.copyWith(
                            color: tokens.mutedForeground,
                          ),
                          filled: true,
                          fillColor: tokens.input,
                          border: border,
                          enabledBorder: border,
                          focusedBorder: focusedBorder,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: tokens.spacingMd,
                            vertical: tokens.spacingSm,
                          ),
                          constraints: const BoxConstraints(
                            minHeight: kMinInteractiveDimension,
                          ),
                        ),
                      ),
                    ),
                  ),
                  FilledButton(
                    key: const ValueKey('book_go_to_page_submit'),
                    onPressed: _submit,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(56, kMinInteractiveDimension),
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.spacingMd,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(tokens.radiusMd),
                      ),
                    ),
                    child: const Text('Go'),
                  ),
                ],
              ),
              if (_error != null)
                Padding(
                  padding: EdgeInsets.only(top: tokens.spacingXs),
                  child: Text(
                    _error!,
                    key: const ValueKey('book_go_to_page_error'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: tokens.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
        Flexible(
          child: GridView.builder(
            key: const ValueKey('book_page_thumbnails_grid'),
            padding: EdgeInsets.fromLTRB(
              tokens.spacingMd,
              tokens.spacingXs,
              tokens.spacingMd,
              tokens.spacingMd,
            ),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 140,
              mainAxisSpacing: tokens.spacingMd,
              crossAxisSpacing: tokens.spacingSm,
              childAspectRatio: 0.68,
            ),
            itemCount: widget.pageCount,
            itemBuilder: (context, index) {
              final pageNumber = index + 1;
              final isCurrent = pageNumber == widget.currentPage;
              return _PageThumbnailTile(
                pageNumber: pageNumber,
                isCurrent: isCurrent,
                onTap: () => widget.onSelectPage(pageNumber),
                child: widget.thumbnailBuilder(context, pageNumber),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _PageThumbnailTile extends StatelessWidget {
  const _PageThumbnailTile({
    required this.pageNumber,
    required this.isCurrent,
    required this.onTap,
    required this.child,
  });

  final int pageNumber;
  final bool isCurrent;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final radius = BorderRadius.circular(tokens.radiusSm);

    return Semantics(
      button: true,
      selected: isCurrent,
      label: isCurrent
          ? 'Page $pageNumber, where you are now'
          : 'Page $pageNumber',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: isCurrent
            ? tokens.primary.withValues(alpha: 0.12)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          key: ValueKey('book_page_thumbnail_$pageNumber'),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.all(tokens.spacingXs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: tokens.input,
                      borderRadius: radius,
                      border: Border.all(
                        color: isCurrent ? tokens.primary : tokens.border,
                        width: isCurrent ? 2.5 : 1,
                      ),
                    ),
                    child: Padding(
                      padding: EdgeInsets.all(isCurrent ? 2.5 : 1),
                      child: ClipRRect(borderRadius: radius, child: child),
                    ),
                  ),
                ),
                SizedBox(height: tokens.spacingXs),
                Text(
                  '$pageNumber',
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: isCurrent
                        ? tokens.primary
                        : tokens.secondaryForeground,
                    fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
