import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/chat_sticker_item.dart';
import '../theme/quark_tokens.dart';
import 'chat_stickers.dart';

/// One sticker (#4410), drawn [size] square from the art bundled in this
/// package, with no bubble or frame of its own.
///
/// A sticker this app does not have, as when a newer app sent one, is a gray
/// rounded square with the sticker's name in it rather than an error, so the
/// reader still learns what was sent. Either way it fetches nothing: the art
/// is an asset. A screen reader hears "Sticker: " and the name. Nothing here
/// animates.
///
/// Key prefixes: `chat_sticker_missing_<id>` on the placeholder of a sticker
/// this app does not have.
///
/// ```dart
/// ChatStickerImage(sticker: ChatStickers.catalog.first);
/// ```
class ChatStickerImage extends StatelessWidget {
  /// Creates the image of [sticker], [size] square.
  const ChatStickerImage({
    required this.sticker,
    this.size = messageSize,
    super.key,
  });

  /// The sticker to draw. Only its pack, id and name are read.
  final ChatStickerItem sticker;

  /// The width and height, in logical pixels.
  final double size;

  /// How big a sticker is in a message.
  static const double messageSize = 140;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final known = ChatStickers.find(sticker.pack, sticker.id);
    return Semantics(
      image: true,
      label: 'Sticker: ${sticker.name}',
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: size,
          child: known != null
              ? SvgPicture.asset(
                  ChatStickers.assetOf(known),
                  package: ChatStickers.assetPackage,
                  width: size,
                  height: size,
                )
              : DecoratedBox(
                  key: ValueKey('chat_sticker_missing_${sticker.id}'),
                  decoration: BoxDecoration(
                    color: tokens.mutedForeground.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(tokens.radiusLg),
                  ),
                  child: Padding(
                    padding: EdgeInsets.all(tokens.spacingSm),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          QuarkIcons.image_outlined,
                          size: size / 4,
                          color: tokens.mutedForeground,
                        ),
                        if (size >= 64)
                          Text(
                            sticker.name,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: tokens.mutedForeground),
                          ),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
