import 'package:quark/utils/file_kind.dart';

/// What a copy of a Quark document, spreadsheet or presentation leaves the
/// Quark as (#5875). Nothing but Quark opens the files it stores.
enum CopyFormat {
  /// Looks the same on any phone. Built in the app, from a document.
  pdf('PDF', '.pdf'),

  /// A workbook, every tab a worksheet.
  excel('Excel', '.xlsx'),

  /// A slideshow, its pictures embedded.
  powerPoint('PowerPoint', '.pptx'),

  /// The file as the Quark stores it.
  quark('Quark file', null);

  const CopyFormat(this.label, this.extension);

  /// What the app is called that most people open it with.
  final String label;

  /// What the copy's name ends in, or null to keep the file's own.
  final String? extension;

  /// What the file [name] can be sent as, the best choice first. Empty for a
  /// file that goes out as it is.
  static List<CopyFormat> forSending(String name) =>
      switch (fileKindForName(name)) {
        FileKind.qdoc => const [pdf, quark],
        FileKind.qsheet => const [excel, quark],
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
