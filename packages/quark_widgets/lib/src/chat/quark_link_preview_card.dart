import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_tappable.dart';
import '../models/chat_link_preview_item.dart';
import '../theme/quark_tokens.dart';

/// A web page's preview in chat (#4637): its picture, its title, and the
/// site it is on, drawn under a message or above the composer before send.
///
/// Everything but the address came from the page, so it is drawn as plain
/// text, never as Markdown or a mention, and cut short: the title at two
/// lines, the site and the description at one and two. The line naming the
/// site always ends with the real host of [ChatLinkPreviewItem.url], so a
/// page that titles itself as a bank still says where it is. The picture is
/// the bytes the message carries, drawn with `Image.memory`; the card never
/// fetches anything.
///
/// A tap fires [onOpen], which opens the address the way a link in the text
/// does; null leaves the card inert. With [onRemove], an x at its end takes
/// the card off before the message is sent.
///
/// Key prefixes: `link_preview_<id>` on the card's tap target and
/// `link_preview_remove_<id>` on the x.
///
/// ```dart
/// QuarkLinkPreviewCard(
///   id: 'composer',
///   preview: controller.composerLinkPreview!,
///   onRemove: controller.removeComposerLinkPreview,
/// );
/// ```
class QuarkLinkPreviewCard extends StatelessWidget {
  /// Creates the card for [preview].
  const QuarkLinkPreviewCard({
    required this.id,
    required this.preview,
    this.onOpen,
    this.onRemove,
    super.key,
  });

  /// What the card's keys are built from: the message's id, or `composer`.
  final String id;

  /// The preview to draw.
  final ChatLinkPreviewItem preview;

  /// Called when the card is tapped. Null leaves it inert.
  final VoidCallback? onOpen;

  /// Called when the x is pressed. Null leaves the x out.
  final VoidCallback? onRemove;

  /// The widest the card grows.
  static const double maxWidth = 420;

  /// The side of the square the picture is drawn in.
  static const double imageSize = 64;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final host = preview.url.host;
    final site = preview.siteName;
    final title = preview.title;
    final description = preview.description;
    final image = preview.image;
    final onRemove = this.onRemove;
    final siteLine = site == null || site.isEmpty || site == host
        ? host
        : '$site · $host';
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxWidth),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: tokens.card,
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            border: Border.all(color: tokens.border),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Semantics(
                  // Its own node: merged into the message's, a click anywhere on the
                  // message would be a click on this in a browser.
                  container: true,
                  button: onOpen != null,
                  link: onOpen != null,
                  child: QuarkTappable(
                    key: ValueKey('link_preview_$id'),
                    onTap: onOpen,
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    child: Padding(
                      padding: EdgeInsets.all(tokens.spacingSm),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (image != null && image.isNotEmpty) ...[
                            ClipRRect(
                              borderRadius: BorderRadius.circular(
                                tokens.radiusSm,
                              ),
                              child: SizedBox.square(
                                dimension: imageSize,
                                child: Image.memory(
                                  image,
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true,
                                  excludeFromSemantics: true,
                                  // Bytes that do not decode are no picture.
                                  errorBuilder: (_, _, _) =>
                                      ColoredBox(color: tokens.input),
                                ),
                              ),
                            ),
                            SizedBox(width: tokens.spacingSm),
                          ],
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      QuarkIcons.link,
                                      size: 14,
                                      color: tokens.mutedForeground,
                                    ),
                                    SizedBox(width: tokens.spacingXs),
                                    Flexible(
                                      child: Text(
                                        siteLine,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: tokens.mutedForeground,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                Text(
                                  title == null || title.isEmpty ? host : title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: tokens.foreground,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (description != null &&
                                    description.isNotEmpty)
                                  Text(
                                    description,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: tokens.mutedForeground,
                                      fontSize: 12,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (onRemove != null)
                IconButton(
                  key: ValueKey('link_preview_remove_$id'),
                  tooltip: 'Remove preview',
                  iconSize: 18,
                  color: tokens.mutedForeground,
                  icon: const Icon(QuarkIcons.close),
                  onPressed: onRemove,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
