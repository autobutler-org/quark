import 'package:material_ui/material_ui.dart';

/// The picture of a household emoji (#5366), one someone added to the Quark,
/// fitted whole into a [size] square.
///
/// [image] is the caller's, already on this device: which emoji a message
/// uses is private, so drawing one must not fetch it. A picture that can't be
/// read is drawn as `:name:` rather than as an error. It says nothing to a
/// screen reader; whatever it is drawn in names it. Nothing here animates.
///
/// It has no keys: the button, row or text it is part of does.
///
/// ```dart
/// ChatHouseholdEmojiImage(name: 'our-dog', image: MemoryImage(png), size: 24);
/// ```
class ChatHouseholdEmojiImage extends StatelessWidget {
  /// Creates the picture [image] of the emoji [name].
  const ChatHouseholdEmojiImage({
    required this.name,
    required this.image,
    required this.size,
    super.key,
  });

  /// The emoji's name, without colons.
  final String name;

  /// Its picture.
  final ImageProvider image;

  /// The width and height, in logical pixels.
  final double size;

  @override
  Widget build(BuildContext context) => Image(
    image: image,
    width: size,
    height: size,
    fit: BoxFit.contain,
    gaplessPlayback: true,
    excludeFromSemantics: true,
    errorBuilder: (_, _, _) => SizedBox.square(
      dimension: size,
      child: FittedBox(child: Text(':$name:')),
    ),
  );
}
