import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/kept_albums_controller.dart';
import 'package:quark/utils/kept_albums_text.dart';
import 'package:quark/widgets/photos/album_actions_menu.dart';
import 'package:quark/widgets/photos/keep_album_dialog.dart';
import 'package:quark/widgets/settings/kept_albums_setting.dart';

/// #4522: albums kept for offline viewing also run on macOS, Linux and
/// Windows, so no string about them may say "phone".
void main() {
  final noPhone = isNot(contains(RegExp('phone', caseSensitive: false)));

  test('every kept-album string avoids the word phone', () {
    final strings = [
      KeptAlbumsText.keepEntry,
      KeptAlbumsText.stopKeepingEntry,
      KeptAlbumsText.keepDialogTitle('Trips'),
      KeptAlbumsText.downloadingMessage('Trips'),
      KeptAlbumsText.noLongerKeptMessage('Trips'),
      KeptAlbumsText.settingsTitle,
      KeptAlbumsText.settingsEmpty,
    ];
    for (final s in strings) {
      expect(s, noPhone);
    }
  });

  for (final platform in TargetPlatform.values) {
    testWidgets('menu, dialog and Settings avoid "phone" on $platform', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final texts = <String>[];
      final controller = KeptAlbumsController(
        load: () async => const [],
        save: (_) async {},
        listAlbumItems: (_) async => const [],
        fetchPreview: (path, {serial}) async => null,
        fetchPhoto: (path, {serial}) async => null,
        keep:
            (
              path, {
              serial,
              host,
              account,
              required rendition,
              required download,
            }) async => 0,
        release: (path, {serial, host, account, required rendition}) async =>
            true,
        isMetered: () async => false,
        events: const Stream.empty(),
        albumChanges: const Stream.empty(),
        scope: () => (host: 'https://quark.local', account: 'ada'),
      );
      addTearDown(controller.dispose);
      await controller.start();

      Future<void> pumpAndCollect(Widget child) async {
        await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
        await tester.pumpAndSettle();
        texts.addAll(
          tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? ''),
        );
      }

      await pumpAndCollect(KeptAlbumsSetting(controller: controller));

      await pumpAndCollect(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => unawaited(
              KeepAlbumDialog.show(context, albumName: 'Trips', photoCount: 3),
            ),
            child: const Text('open'),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      texts.addAll(
        tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? ''),
      );
      await tester.tap(find.byKey(const ValueKey('keep_album_cancel')));
      await tester.pumpAndSettle();

      for (final kept in [false, true]) {
        await pumpAndCollect(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => AlbumActionsMenu(
                onRename: () {},
                onCreateSubAlbum: () {},
                onDelete: () {},
                onKeepOnPhone: () {},
                isKeptOnPhone: kept,
              ).showAt(context, Offset.zero),
              child: const Text('menu'),
            ),
          ),
        );
        await tester.tap(find.text('menu'));
        await tester.pumpAndSettle();
        texts.addAll(
          tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? ''),
        );
        await tester.tapAt(const Offset(1, 1));
        await tester.pumpAndSettle();
      }

      expect(texts.where((t) => t.toLowerCase().contains('phone')), isEmpty);
      expect(texts, contains(KeptAlbumsText.settingsTitle));
      expect(texts, contains(KeptAlbumsText.keepEntry));
      expect(texts, contains(KeptAlbumsText.stopKeepingEntry));
    });
  }
}
