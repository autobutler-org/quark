import 'package:quark/utils/file_kind.dart';

/// What a copy of a Quark document, spreadsheet or presentation leaves the
/// Quark as (#5875). Nothing but Quark opens the files it stores.
enum CopyFormat {
  /// A document anyone can edit.
  word('Word', '.docx'),

  /// Looks the same on any phone. Built in the app, from a document.
  pdf('PDF', '.pdf'),

  /// A workbook, every tab a worksheet.
  excel('Excel', '.xlsx'),

  /// One tab of a spreadsheet, each cell as it shows, for any app that reads
  /// a table (#6095).
  csv('CSV', '.csv'),

  /// A slideshow, its pictures embedded.
  powerPoint('PowerPoint', '.pptx'),

  /// A document's words, without their formatting.
  text('Plain text', '.txt'),

  /// A document as Markdown: headings, emphasis, lists, quotes, code and
  /// links, without colors or alignment.
  markdown('Markdown', '.md'),

  /// A document as one self-contained web page, its formatting kept.
  html('Web page', '.html'),

  /// The file as the Quark stores it.
  quark('Quark file', null);

  const CopyFormat(this.label, this.extension);

  /// What the app is called that most people open it with.
  final String label;

  /// What the copy's name ends in, or null to keep the file's own.
  final String? extension;

  /// How a list of formats offers this one. The Quark file says what it is
  /// for, since its name alone tells nobody.
  String get choiceLabel =>
      this == quark ? 'Quark file, to open in another Quark' : label;

  /// Whether only a Quark from #6095 on writes this format, so an older one
  /// answers that it has no such export.
  bool get needsRecentQuark => this == markdown || this == html || this == csv;

  /// What the message says after a download in this format.
  String get savedMessage => switch (this) {
    text => 'Saved as plain text',
    html => 'Saved as a web page',
    quark => 'Saved as a Quark file',
    _ => 'Saved as $label',
  };

  /// What the file [name] can be sent as, the best choice first. Empty for a
  /// file that goes out as it is.
  static List<CopyFormat> forSending(String name) =>
      switch (fileKindForName(name)) {
        FileKind.qdoc => const [pdf, word, quark],
        FileKind.qsheet => const [excel, quark],
        _ => forDownload(name),
      };

  /// What the file [name] can be downloaded as, the best choice first: a
  /// document someone saves is one to go on writing, so Word leads. Empty for
  /// a file that downloads as it is.
  static List<CopyFormat> forDownload(String name) =>
      switch (fileKindForName(name)) {
        FileKind.qdoc => const [word, pdf, text, markdown, html, quark],
        FileKind.qsheet => const [excel, csv, quark],
        FileKind.qslide => const [powerPoint, quark],
        _ => const [],
      };

  /// What a copy of the file [name] in this format is called.
  String nameFor(String name) {
    final extension = this.extension;
    final dot = name.lastIndexOf('.');
    if (extension == null || dot < 0) return name;
    return '${name.substring(0, dot)}$extension';
  }
}
