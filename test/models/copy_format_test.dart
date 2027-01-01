import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/copy_format.dart';

/// #5875 and #6095: what a document, spreadsheet or presentation leaves the
/// Quark as.
void main() {
  test('a document downloads as Word first, then every other format', () {
    expect(CopyFormat.forDownload('Trip.qdoc'), [
      CopyFormat.word,
      CopyFormat.pdf,
      CopyFormat.text,
      CopyFormat.markdown,
      CopyFormat.html,
      CopyFormat.quark,
    ]);
    expect(CopyFormat.forDownload('Budget.qsheet'), [
      CopyFormat.excel,
      CopyFormat.csv,
      CopyFormat.quark,
    ]);
    expect(CopyFormat.forDownload('Talk.qslide'), [
      CopyFormat.powerPoint,
      CopyFormat.quark,
    ]);
    expect(CopyFormat.forDownload('photo.jpg'), isEmpty);
  });

  test('sending a document still offers PDF, Word and the Quark file', () {
    expect(CopyFormat.forSending('Trip.qdoc'), [
      CopyFormat.pdf,
      CopyFormat.word,
      CopyFormat.quark,
    ]);
  });

  test('Markdown and Web page name the copy and the message', () {
    expect(CopyFormat.markdown.nameFor('Trip.v2.qdoc'), 'Trip.v2.md');
    expect(CopyFormat.html.nameFor('Trip.v2.qdoc'), 'Trip.v2.html');
    expect(CopyFormat.markdown.choiceLabel, 'Markdown');
    expect(CopyFormat.html.choiceLabel, 'Web page');
    expect(CopyFormat.markdown.savedMessage, 'Saved as Markdown');
    expect(CopyFormat.html.savedMessage, 'Saved as a web page');
  });

  test('only the formats a recent Quark writes need one', () {
    expect(CopyFormat.values.where((format) => format.needsRecentQuark), [
      CopyFormat.csv,
      CopyFormat.markdown,
      CopyFormat.html,
    ]);
  });
}
