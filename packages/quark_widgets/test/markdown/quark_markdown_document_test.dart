import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Client-side word and character counts on [QuarkMarkdownDocument] (#3275).
void main() {
  test('empty and whitespace-only markdown count zero', () {
    expect(const QuarkMarkdownDocument.empty().words, 0);
    expect(const QuarkMarkdownDocument.empty().characters, 0);

    final blank = QuarkMarkdownDocument.parse('   \n\t\n  ');
    expect(blank.words, 0);
    expect(blank.characters, 0);
  });

  test('counts visible prose without inflating for markdown syntax', () {
    final doc = QuarkMarkdownDocument.parse(
      '# Trip notes\n\n'
      'Hello **world** and [a link](https://example.com/long/url)!\n\n'
      '![ignored image](https://example.com/cat.png)\n\n'
      '| City | Nights |\n'
      '| --- | ---: |\n'
      '| Lisbon | 3 |\n',
    );

    // Words: Trip, notes (2) + Hello, world, and, a, link! (5) +
    // City, Nights, Lisbon, 3 (4) = 11.
    expect(doc.words, 11);
    // Characters: "Trip notes" (10) + "Hello world and a link!" (23) +
    // "City" (4) + "Nights" (6) + "Lisbon" (6) + "3" (1) = 50.
    expect(doc.characters, 50);
  });

  test('keeps inline formatted spans as one word and separates blocks', () {
    final doc = QuarkMarkdownDocument.parse(
      'foo**bar** baz\n\n'
      '- first item\n'
      '- second item\n',
    );

    // "foobar baz" (2 words, 10 chars) + "first item" (2, 10) +
    // "second item" (2, 11) = 6 words, 31 chars.
    expect(doc.words, 6);
    expect(doc.characters, 31);
  });

  test('counts unicode runes rather than UTF-16 code units', () {
    final doc = QuarkMarkdownDocument.parse('Café 🚀');
    expect(doc.words, 2);
    expect(doc.characters, 6);
  });
}
