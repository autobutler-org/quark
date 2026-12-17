// cspell:ignore haha
import '../models/chat_sticker_item.dart';

/// The sticker packs bundled with the app (#4410) and how to find a sticker
/// in them.
///
/// Each pack is a directory of SVG files under `assets/stickers/<pack>/` in
/// this package, one per sticker named by its id, and this class is its
/// manifest. The art ships inside the app, so drawing a sticker never makes a
/// network request. The `quark` pack was drawn for Quark and is under the
/// repository's license; its `LICENSE` file sits beside the art.
abstract final class ChatStickers {
  /// The pack every sticker in [catalog] belongs to.
  static const String quarkPack = 'quark';

  /// The package that holds the art, for `SvgPicture.asset`'s `package`.
  static const String assetPackage = 'quark_widgets';

  /// Every bundled sticker, in picker order. Stickers that share a
  /// [ChatStickerItem.group] are listed together.
  static const List<ChatStickerItem> catalog = [
    ChatStickerItem(
      pack: quarkPack,
      id: 'waving-cat',
      name: 'waving cat',
      group: 'Greetings',
      tags: ['hello', 'hi', 'good morning', 'wave'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'hello-dog',
      name: 'hello dog',
      group: 'Greetings',
      tags: ['hi', 'wave'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'good-morning',
      name: 'good morning sun',
      group: 'Greetings',
      tags: ['morning', 'wake up', 'sunny'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'good-night',
      name: 'good night moon',
      group: 'Greetings',
      tags: ['night', 'sleep', 'bed', 'sweet dreams'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'on-my-way',
      name: 'on my way',
      group: 'Greetings',
      tags: ['car', 'coming', 'driving', 'leaving now'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'thumbs-up-dog',
      name: 'thumbs-up dog',
      group: 'Reactions',
      tags: ['yes', 'ok', 'good', 'like', 'agree'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'laughing-cat',
      name: 'laughing cat',
      group: 'Reactions',
      tags: ['funny', 'haha', 'lol', 'joke'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'love-heart',
      name: 'happy heart',
      group: 'Reactions',
      tags: ['love', 'like'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'party',
      name: 'party popper',
      group: 'Reactions',
      tags: ['congratulations', 'celebrate', 'hooray', 'yay'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'wow-cat',
      name: 'surprised cat',
      group: 'Reactions',
      tags: ['wow', 'shocked', 'omg'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'sad-dog',
      name: 'sad dog',
      group: 'Reactions',
      tags: ['sorry', 'miss you', 'cry'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'gold-star',
      name: 'gold star',
      group: 'Reactions',
      tags: ['great job', 'well done', 'proud'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'big-hug',
      name: 'big hug',
      group: 'Family',
      tags: ['hugs', 'love', 'hearts'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'home',
      name: 'home',
      group: 'Family',
      tags: ['house', 'home safe', 'back home'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'birthday-cake',
      name: 'birthday cake',
      group: 'Family',
      tags: ['happy birthday', 'candles', 'party'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'gift',
      name: 'gift',
      group: 'Family',
      tags: ['present', 'thank you', 'birthday'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'thank-you-flowers',
      name: 'thank-you flower',
      group: 'Family',
      tags: ['thanks', 'thank you', 'flowers'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'coffee',
      name: 'coffee',
      group: 'Food',
      tags: ['tea', 'cup', 'morning'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'pizza',
      name: 'pizza',
      group: 'Food',
      tags: ['dinner', 'lunch'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'cookie',
      name: 'cookie',
      group: 'Food',
      tags: ['snack', 'treat', 'baking'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'ice-cream',
      name: 'ice cream',
      group: 'Food',
      tags: ['dessert', 'treat', 'summer'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'dinner-time',
      name: 'dinner time',
      group: 'Food',
      tags: ['dinner', 'lunch', 'eat', 'food'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'sleepy-cat',
      name: 'sleepy cat',
      group: 'Pets',
      tags: ['sleep', 'tired', 'nap', 'good night'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'happy-dog',
      name: 'happy dog',
      group: 'Pets',
      tags: ['excited', 'puppy'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'paw-print',
      name: 'paw print',
      group: 'Pets',
      tags: ['pet', 'paw', 'love'],
    ),
    ChatStickerItem(
      pack: quarkPack,
      id: 'goldfish',
      name: 'goldfish',
      group: 'Pets',
      tags: ['fish', 'pet'],
    ),
  ];

  /// The sticker [id] of [pack] in [catalog], or null when this app has no
  /// such sticker, as when a newer app sent it.
  static ChatStickerItem? find(String pack, String id) {
    for (final sticker in catalog) {
      if (sticker.pack == pack && sticker.id == id) return sticker;
    }
    return null;
  }

  /// Where [sticker]'s art sits in this package's assets.
  static String assetOf(ChatStickerItem sticker) =>
      'assets/stickers/${sticker.pack}/${sticker.id}.svg';

  /// The stickers of [catalog] whose name or a tag contains [query], ignoring
  /// case and the space around it, in catalog order. A blank query is all of
  /// them.
  static List<ChatStickerItem> search(String query) {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return catalog;
    return [
      for (final sticker in catalog)
        if (sticker.name.contains(needle) ||
            sticker.tags.any((tag) => tag.contains(needle)))
          sticker,
    ];
  }

  /// What a sticker message says in its text, which an app that knows
  /// nothing of stickers shows in its place: `[Sticker: waving cat]`.
  static String fallbackText(ChatStickerItem sticker) =>
      '[Sticker: ${sticker.name}]';
}
