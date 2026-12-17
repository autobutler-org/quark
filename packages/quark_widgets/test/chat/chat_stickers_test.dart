import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The bundled sticker pack (#4410): its manifest matches its art, the art is
/// small and self-contained, and search and lookup find what they should.
void main() {
  final dir = Directory('assets/stickers/${ChatStickers.quarkPack}');
  List<File> svgs() => [
    for (final entity in dir.listSync())
      if (entity is File && entity.path.endsWith('.svg')) entity,
  ];

  test('the pack has at least 24 stickers in five groups', () {
    expect(ChatStickers.catalog.length, greaterThanOrEqualTo(24));
    expect(
      {for (final s in ChatStickers.catalog) s.group},
      {'Greetings', 'Reactions', 'Family', 'Food', 'Pets'},
    );
  });

  test('every sticker has art and every piece of art is in the manifest', () {
    final files = {for (final file in svgs()) file.uri.pathSegments.last};
    final ids = <String>{};
    for (final sticker in ChatStickers.catalog) {
      expect(ids.add(sticker.id), isTrue, reason: 'duplicate ${sticker.id}');
      expect(sticker.pack, ChatStickers.quarkPack);
      expect(sticker.name, sticker.name.toLowerCase());
      expect(
        ChatStickers.assetOf(sticker),
        'assets/stickers/quark/${sticker.id}.svg',
      );
    }
    expect(files, {for (final id in ids) '$id.svg'});
  });

  test('the art ships with its license', () {
    final license = File('${dir.path}/LICENSE.txt').readAsStringSync();
    expect(license, contains('drawn for Quark'));
    expect(license, contains('MIT No Attribution'));
  });

  test('the art is small and refers to nothing outside itself', () {
    var total = 0;
    for (final file in svgs()) {
      final svg = file.readAsStringSync();
      total += file.lengthSync();
      expect(
        file.lengthSync(),
        lessThan(50 * 1024),
        reason: '${file.path} is over 50 KB',
      );
      // The namespace is the only address in it: no linked image, font or
      // stylesheet that a renderer could go and fetch.
      expect(
        svg.replaceAll('xmlns="http://www.w3.org/2000/svg"', ''),
        isNot(matches(RegExp(r'https?:|href|@import|url\('))),
        reason: file.path,
      );
      expect(svg, isNot(contains('<text')), reason: file.path);
    }
    expect(total, lessThan(1536 * 1024));
  });

  test('search matches names and tags, ignoring case and space', () {
    expect(ChatStickers.search('  '), ChatStickers.catalog);
    expect([
      for (final s in ChatStickers.search(' CAT ')) s.id,
    ], containsAll(['waving-cat', 'laughing-cat', 'wow-cat', 'sleepy-cat']));
    expect(
      [for (final s in ChatStickers.search('congratulations')) s.id],
      ['party'],
    );
    expect(ChatStickers.search('zebra'), isEmpty);
  });

  test('find knows the bundled stickers and nothing else', () {
    expect(ChatStickers.find('quark', 'pizza')?.name, 'pizza');
    expect(ChatStickers.find('quark', 'dancing-llama'), isNull);
    expect(ChatStickers.find('other', 'pizza'), isNull);
  });

  test('the fallback caption names the sticker', () {
    expect(
      ChatStickers.fallbackText(ChatStickers.find('quark', 'waving-cat')!),
      '[Sticker: waving cat]',
    );
  });
}
