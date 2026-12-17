import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A sticker in a message (#4410): the bundled art, or a placeholder with
/// its name when this app has no such sticker.
void main() {
  testBothViewports('draws a bundled sticker from its asset at 140dp', (
    tester,
    size,
  ) async {
    final sticker = ChatStickers.find('quark', 'waving-cat')!;
    await pumpAt(
      tester,
      Center(child: ChatStickerImage(sticker: sticker)),
      size: size,
    );

    final picture = tester.widget<SvgPicture>(find.byType(SvgPicture));
    final loader = picture.bytesLoader as SvgAssetLoader;
    expect(loader.assetName, 'assets/stickers/quark/waving-cat.svg');
    expect(loader.packageName, 'quark_widgets');
    expect(tester.getSize(find.byType(ChatStickerImage)), const Size(140, 140));
    expect(
      find.byKey(const ValueKey('chat_sticker_missing_waving-cat')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('a sticker this app lacks is a placeholder with its name', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const Center(
        child: ChatStickerImage(
          sticker: ChatStickerItem(
            pack: 'quark',
            id: 'dancing-llama',
            name: 'dancing llama',
          ),
        ),
      ),
      size: size,
    );

    expect(
      find.byKey(const ValueKey('chat_sticker_missing_dancing-llama')),
      findsOneWidget,
    );
    expect(find.text('dancing llama'), findsOneWidget);
    expect(find.byType(SvgPicture), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a screen reader hears the sticker name', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpAt(
      tester,
      Center(
        child: ChatStickerImage(sticker: ChatStickers.find('quark', 'pizza')!),
      ),
    );

    expect(find.bySemanticsLabel('Sticker: pizza'), findsOneWidget);
    handle.dispose();
  });
}
