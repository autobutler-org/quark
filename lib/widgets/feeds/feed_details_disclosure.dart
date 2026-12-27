import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Interactive collapsible section rendered for sanitized `<details>` and
/// `<summary>` HTML elements in a feed article (#3716).
class FeedDetailsDisclosure extends StatefulWidget {
  /// Creates a collapsible article disclosure block.
  const FeedDetailsDisclosure({
    required this.summary,
    required this.children,
    this.initiallyExpanded = false,
    super.key,
  });

  /// Clickable heading text rendered beside the expand/collapse chevron.
  final String summary;

  /// Body widgets shown when expanded.
  final List<Widget> children;

  /// Whether the disclosure starts expanded (from HTML `open` attribute).
  final bool initiallyExpanded;

  @override
  State<FeedDetailsDisclosure> createState() => _FeedDetailsDisclosureState();
}

class _FeedDetailsDisclosureState extends State<FeedDetailsDisclosure> {
  late bool _expanded = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Container(
      decoration: BoxDecoration(
        color: tokens.sidebar.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: kMinInteractiveDimension,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.spacingMd,
                  vertical: tokens.spacingSm,
                ),
                child: Row(
                  spacing: tokens.spacingSm,
                  children: [
                    Icon(
                      _expanded
                          ? QuarkIcons.expand_less
                          : QuarkIcons.expand_more,
                      size: 18,
                      color: tokens.secondaryForeground,
                    ),
                    Expanded(
                      child: Text(
                        widget.summary,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: tokens.foreground,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_expanded && widget.children.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(
                left: tokens.spacingMd,
                right: tokens.spacingMd,
                bottom: tokens.spacingMd,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: tokens.spacingSm,
                children: widget.children,
              ),
            ),
        ],
      ),
    );
  }
}
