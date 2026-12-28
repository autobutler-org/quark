import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/picture_size.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The picture of a photo or a video in the chat thread.
///
/// [load] produces image bytes: the photo itself, or one frame of a video.
/// They fill the box this is given and are decoded at that size, not the
/// photo's own (#5836). Without [size] the picture is measured first, and
/// [onSize] hears the answer. A null result leaves the frame blank. When
/// [reportFailure] is set, a thrown error draws the image glyph instead.
/// Bytes this device can't decode call [onDecodeFailed].
class ChatAttachmentPreview extends StatefulWidget {
  /// Creates a preview that loads itself from [load].
  const ChatAttachmentPreview({
    required this.load,
    this.size,
    this.onSize,
    this.onDecodeFailed,
    this.reportFailure = true,
    super.key,
  });

  /// Decrypts or renders the preview. Called once. Null means there is no
  /// picture to show.
  final Future<Uint8List?> Function() load;

  /// The picture's size as displayed, or null when it is not known.
  final ({int width, int height})? size;

  /// Called with the measured size when [size] is null.
  final ValueChanged<({int width, int height})>? onSize;

  /// Called when the loaded bytes are not a picture this device can decode.
  final VoidCallback? onDecodeFailed;

  /// Whether a thrown [load] draws the image glyph. A video leaves this
  /// false so a decoder miss stays an empty frame under the play control.
  final bool reportFailure;

  @override
  State<ChatAttachmentPreview> createState() => _ChatAttachmentPreviewState();
}

class _ChatAttachmentPreviewState extends State<ChatAttachmentPreview> {
  Uint8List? _bytes;
  ({int width, int height})? _size;
  String? _error;
  bool _settled = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await widget.load();
      final known = widget.size;
      final size = bytes == null ? null : known ?? await pictureSize(bytes);
      if (!mounted) return;
      setState(() {
        _bytes = size == null ? null : bytes;
        _size = size;
        _settled = true;
      });
      if (bytes == null) return;
      if (size == null) {
        widget.onDecodeFailed?.call();
      } else if (known == null) {
        widget.onSize?.call(size);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _settled = true;
        if (widget.reportFailure) {
          _error = Errors.message(error, 'open the image');
        }
      });
    }
  }

  /// [bytes] covering [box], decoded no larger than that takes and never
  /// larger than it is.
  ImageProvider _provider(Uint8List bytes, Size box) {
    final size = _size!;
    final scale =
        math.max(box.width / size.width, box.height / size.height) *
        MediaQuery.devicePixelRatioOf(context);
    final image = MemoryImage(bytes);
    if (!scale.isFinite || scale <= 0) return image;
    // Never enlarged: ResizeImage stops at the bytes' own size.
    return size.width >= size.height
        ? ResizeImage(image, height: math.max(1, (size.height * scale).ceil()))
        : ResizeImage(image, width: math.max(1, (size.width * scale).ceil()));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final glyph = Icon(
      QuarkIcons.image_outlined,
      size: 20,
      color: tokens.mutedForeground,
    );
    final bytes = _bytes;
    if (bytes != null) {
      return LayoutBuilder(
        builder: (context, constraints) => Image(
          image: _provider(bytes, constraints.biggest),
          fit: BoxFit.cover,
          gaplessPlayback: true,
          width: double.infinity,
          height: double.infinity,
          // The picture beside it says what it is.
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) {
            // Not while building: the caller rebuilds the message.
            scheduleMicrotask(() {
              if (mounted) widget.onDecodeFailed?.call();
            });
            return Center(child: glyph);
          },
        ),
      );
    }
    return ColoredBox(
      color: tokens.input,
      child: Center(
        child: !_settled
            ? const QuarkLoader(size: 20)
            : _error == null
            ? const SizedBox.shrink()
            : glyph,
      ),
    );
  }
}
