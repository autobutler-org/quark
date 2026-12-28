import 'dart:math' as math;

import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../../core/quark_tappable.dart';
import '../../../models/chat_attachment_item.dart';
import '../../../theme/quark_tokens.dart';
import '../../chat_attachment_tile.dart';

/// One attachment of a message in the thread (#5836).
///
/// A photo or a video is the picture [thumbnailBuilder] builds and nothing
/// else: no card, border, name, size or buttons. It is whole and in its own
/// shape, at most [maxWidth] by [maxHeight] and never scaled up, from
/// [ChatAttachmentItem.width] and [ChatAttachmentItem.height]; one longer
/// than [maxAspect] to one is cropped to that. Until the size is known it
/// stands in a [placeholderSize] box. A video has a play mark over it. A tap
/// fires [onOpen], or [onPlay] for a video, and holding it down fires
/// [onHold]. A screen reader hears the kind and the file name, and finds
/// [onSaveToDevice] and [onSaveToFiles] as custom actions.
///
/// A voice message (#5837) is what [voiceBuilder] builds, or a card without
/// buttons when there is no builder.
///
/// Any other file is a `ChatAttachmentTile` with its buttons, and so are a
/// photo [thumbnailBuilder] returns null for and a video with no builder.
///
/// A part of `ChatMessageRow`, tested through `QuarkMessageList`.
///
/// Key prefixes: `chat_attachment_<id>` on the picture,
/// `chat_attachment_play_<id>` on a video's play mark, and those of
/// `ChatAttachmentTile`.
///
/// ```dart
/// ChatMessageAttachment(
///   item: item,
///   thumbnailBuilder: (context, item) => pictureOf(item),
///   onOpen: () => open(item),
///   onHold: (position) => openMenu(position, item),
/// )
/// ```
class ChatMessageAttachment extends StatelessWidget {
  /// Creates the attachment for [item].
  const ChatMessageAttachment({
    required this.item,
    this.thumbnailBuilder,
    this.voiceBuilder,
    this.onOpen,
    this.onPlay,
    this.onSaveToDevice,
    this.onSaveToFiles,
    this.onHold,
    super.key,
  });

  /// The file to draw.
  final ChatAttachmentItem item;

  /// Builds the picture, which fills the box it is given.
  final Widget? Function(BuildContext context, ChatAttachmentItem item)?
  thumbnailBuilder;

  /// Builds the player of a voice message, usually a `QuarkVoiceMessage`.
  final Widget Function(BuildContext context, ChatAttachmentItem item)?
  voiceBuilder;

  /// Called when a photo or a file is tapped. Null leaves it inert.
  final VoidCallback? onOpen;

  /// Called when a video is tapped. Null leaves it inert.
  final VoidCallback? onPlay;

  /// Saves the file to this device. Null leaves that action out.
  final VoidCallback? onSaveToDevice;

  /// Saves the file to the reader's own files. Null leaves that action out.
  final VoidCallback? onSaveToFiles;

  /// Called with the global position a finger or a mouse button is held down
  /// at on a photo or a video. Null leaves the hold to what is above.
  final ValueChanged<Offset>? onHold;

  /// The widest a picture is drawn.
  static const double maxWidth = 400;

  /// The tallest a picture is drawn.
  static const double maxHeight = 480;

  /// The longest shape drawn whole, as its long side over its short one.
  static const double maxAspect = 3;

  /// The box of a picture whose size is not known yet.
  static const Size placeholderSize = Size(280, 160);

  /// The box [item] is drawn in where there is room for it.
  static Size sizeOf(ChatAttachmentItem item) {
    final width = item.width?.toDouble();
    final height = item.height?.toDouble();
    if (width == null || height == null || width <= 0 || height <= 0) {
      return placeholderSize;
    }
    final shown = Size(
      math.min(width, height * maxAspect),
      math.min(height, width * maxAspect),
    );
    return shown *
        math.min(1, math.min(maxWidth / shown.width, maxHeight / shown.height));
  }

  @override
  Widget build(BuildContext context) {
    final item = this.item;
    if (item.kind == ChatAttachmentKind.voice) {
      return voiceBuilder?.call(context, item) ??
          ChatAttachmentTile(item: item);
    }
    final isVideo = item.kind == ChatAttachmentKind.video;
    final picture = item.kind == ChatAttachmentKind.file
        ? null
        : thumbnailBuilder?.call(context, item);
    if (picture == null && !(isVideo && thumbnailBuilder != null)) {
      return ChatAttachmentTile(
        item: item,
        onOpen: onOpen,
        onPlay: onPlay,
        onSaveToDevice: onSaveToDevice,
        onSaveToFiles: onSaveToFiles,
      );
    }
    final tokens = QuarkTokens.of(context);
    final size = sizeOf(item);
    final onTap = isVideo ? onPlay : onOpen;
    final onHold = this.onHold;
    return Semantics(
      // Its own node: merged into the message's, a click anywhere on the
      // message would be a click on this in a browser.
      container: true,
      image: !isVideo,
      button: onTap != null,
      label: '${isVideo ? 'Video' : 'Photo'}, ${item.name}',
      customSemanticsActions: {
        const CustomSemanticsAction(label: 'Save to device'): ?onSaveToDevice,
        const CustomSemanticsAction(label: 'Save to my files'): ?onSaveToFiles,
      },
      child: GestureDetector(
        // The save actions above are a screen reader's way to them, and a
        // long press action here would swallow clicks in a browser.
        excludeFromSemantics: true,
        onLongPressStart: onHold == null
            ? null
            : (details) => onHold(details.globalPosition),
        child: QuarkTappable(
          key: ValueKey('chat_attachment_${item.id}'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(tokens.radiusSm),
          child: ConstrainedBox(
            // A tiny picture is not scaled up, but is still a target.
            constraints: const BoxConstraints(
              minWidth: kMinInteractiveDimension,
              minHeight: kMinInteractiveDimension,
            ),
            child: Align(
              alignment: AlignmentDirectional.topStart,
              widthFactor: 1,
              heightFactor: 1,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: size.width),
                child: AspectRatio(
                  aspectRatio: size.aspectRatio,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(tokens.radiusSm),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Positioned.fill(
                          child: picture ?? ColoredBox(color: tokens.input),
                        ),
                        if (isVideo)
                          DecoratedBox(
                            key: ValueKey('chat_attachment_play_${item.id}'),
                            decoration: BoxDecoration(
                              color: tokens.card,
                              shape: BoxShape.circle,
                              border: Border.all(color: tokens.border),
                            ),
                            child: Padding(
                              padding: EdgeInsets.all(tokens.spacingSm),
                              child: Icon(
                                QuarkIcons.play_arrow,
                                color: onPlay == null
                                    ? tokens.mutedForeground
                                    : tokens.foreground,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
