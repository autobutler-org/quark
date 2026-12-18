import 'dart:convert';

import 'package:flutter/painting.dart' show FontWeight;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show BookParagraphStyle, BookTextAlign;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';

/// #4853, #4856: the book reader's "Text and page" settings are kept on this
/// device for each person, survive a restart, and are forgotten by a reset.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(mockSecureStorage);

  final settings = AppSettings.instance;
  const large = ReaderSettings(
    textSize: 34,
    weight: FontWeight.w600,
    lineHeight: 1.8,
    sideMargin: 36,
    paragraphStyle: BookParagraphStyle.indent,
    textAlign: BookTextAlign.justify,
    letterSpacing: 1.2,
    wordSpacing: 3.5,
  );

  Future<void> load({String? user}) async {
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'One', 'hostAddress': 'http://one.local'},
      ]),
      if (user != null) 'usernames': jsonEncode({'http://one.local': user}),
    });
    await settings.load();
  }

  test('none until something is picked', () async {
    await load(user: 'alice');
    expect(settings.readerSettings, isNull);
  });

  test("each person on the device keeps their own", () async {
    await load(user: 'alice');
    await settings.setReaderSettings(large);
    expect(settings.readerSettings, large);

    await settings.setUsername('bob');
    expect(settings.readerSettings, isNull, reason: "bob has not picked any");

    await settings.setUsername('alice');
    expect(settings.readerSettings, large);
  });

  test('survive a restart', () async {
    await load(user: 'alice');
    await settings.setReaderSettings(large);
    final prefs = await SharedPreferences.getInstance();
    final stored = {for (final key in prefs.getKeys()) key: prefs.get(key)!};

    SharedPreferences.setMockInitialValues(stored);
    await settings.load();
    expect(settings.readerSettings, large);
  });

  test('a reset forgets them', () async {
    await load(user: 'alice');
    await settings.setReaderSettings(large);
    await settings.setReaderSettings(null);
    expect(settings.readerSettings, isNull);
  });

  test('without an account they are the device\'s', () async {
    await load();
    await settings.setReaderSettings(large);
    expect(settings.readerSettings, large);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('readerSettings'), isNotNull);
  });

  group('reading tips seen (#4916)', () {
    test('false until dismissed, kept per account, survives restart', () async {
      await load(user: 'alice');
      expect(settings.readerTipsSeen, isFalse);
      expect(settings.pdfReaderTipsSeen, isFalse);

      await settings.setReaderTipsSeen(true);
      expect(settings.readerTipsSeen, isTrue);
      expect(settings.pdfReaderTipsSeen, isFalse);

      await settings.setUsername('bob');
      expect(settings.readerTipsSeen, isFalse);

      await settings.setPdfReaderTipsSeen(true);
      expect(settings.pdfReaderTipsSeen, isTrue);

      await settings.setUsername('alice');
      expect(settings.readerTipsSeen, isTrue);
      expect(settings.pdfReaderTipsSeen, isFalse);

      // Resetting reader text/page settings does not forget tips seen.
      await settings.setReaderSettings(large);
      await settings.setReaderSettings(null);
      expect(settings.readerTipsSeen, isTrue);

      final prefs = await SharedPreferences.getInstance();
      final stored = {for (final key in prefs.getKeys()) key: prefs.get(key)!};
      SharedPreferences.setMockInitialValues(stored);
      await settings.load();
      expect(settings.readerTipsSeen, isTrue);
      expect(settings.pdfReaderTipsSeen, isFalse);
    });

    test('without an account tips seen is kept device-wide', () async {
      await load();
      expect(settings.readerTipsSeen, isFalse);
      await settings.setReaderTipsSeen(true);
      await settings.setPdfReaderTipsSeen(true);
      expect(settings.readerTipsSeen, isTrue);
      expect(settings.pdfReaderTipsSeen, isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('readerTipsSeen'), isTrue);
      expect(prefs.getBool('pdfReaderTipsSeen'), isTrue);
    });
  });
}
