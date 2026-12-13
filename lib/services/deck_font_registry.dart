import 'package:flutter/services.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark_slides/quark_slides.dart';

/// Fetches the font file at a files-relative path on the device [serial]
/// names, or null when it cannot be read.
typedef DeckFontDownload =
    Future<Uint8List?> Function(String path, {String? serial});

/// Registers [fonts], every style of one [family], with the engine.
typedef DeckFontLoad =
    Future<void> Function(String family, List<Uint8List> fonts);

/// Registers the fonts a presentation carries (`Presentation.fonts`, #3657)
/// with the engine, so its runs that name those families draw in them on
/// web, iOS and Android alike.
///
/// Each font file is fetched and registered once per run of the app, however
/// many times the deck opens. A font that cannot be fetched or loaded is
/// skipped: its text draws in a fallback font, as it did before fonts were
/// carried, and the deck still opens.
///
/// ```dart
/// await DeckFontRegistry.instance.register(deck.fonts, serial: serial);
/// ```
class DeckFontRegistry {
  /// Creates a registry that fetches with [download] and registers with
  /// [load]; both default to the real file download and `FontLoader`.
  DeckFontRegistry({DeckFontDownload? download, DeckFontLoad? load})
    : _download = download ?? _downloadFile,
      _load = load ?? _loadFonts;

  /// The registry the app uses.
  static final instance = DeckFontRegistry();

  final DeckFontDownload _download;
  final DeckFontLoad _load;

  /// The fonts registered so far, by device and file.
  final Set<String> _registered = {};

  /// Fetches every font in [fonts] not registered yet from the device
  /// [serial] names and registers each family's styles together.
  Future<void> register(List<DeckFont> fonts, {String? serial}) async {
    final byFamily = <String, List<Uint8List>>{};
    for (final font in fonts) {
      final path = font.source.trim().replaceAll(RegExp(r'^/+'), '');
      final key = '${serial ?? ''}\u0000$path';
      if (font.family.isEmpty || path.isEmpty || _registered.contains(key)) {
        continue;
      }
      try {
        final bytes = await _download(path, serial: serial);
        if (bytes == null || bytes.isEmpty) continue;
        _registered.add(key);
        byFamily.putIfAbsent(font.family, () => []).add(bytes);
      } catch (_) {
        // The text falls back to another font; the deck still opens.
      }
    }
    for (final MapEntry(key: family, value: files) in byFamily.entries) {
      try {
        await _load(family, files);
      } catch (_) {
        // As above: a font the engine refuses only costs its look.
      }
    }
  }

  static Future<Uint8List?> _downloadFile(String path, {String? serial}) =>
      FilesService.downloadFileBytes(path, serial: serial);

  static Future<void> _loadFonts(String family, List<Uint8List> fonts) {
    final loader = FontLoader(family);
    for (final bytes in fonts) {
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    return loader.load();
  }
}
