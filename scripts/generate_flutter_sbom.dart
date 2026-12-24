// Generates assets/sbom_flutter.json from pubspec.lock.
// Run via: make generate/frontend/sbom
// cspell:ignore Noto notocoloremoji notosanshk notosansjp notosanskr notosanssc notosanssymbols notosanstc
import 'dart:convert';
import 'dart:io';

void main() async {
  final lockFile = File('pubspec.lock');
  if (!lockFile.existsSync()) {
    stderr.writeln('pubspec.lock not found. Run flutter pub get first.');
    exit(1);
  }

  final content = lockFile.readAsStringSync();
  final packages = <Map<String, dynamic>>[];

  // Parse YAML manually — avoids pulling in a yaml dep just for codegen.
  // pubspec.lock has a well-known structure: each package block starts with
  // "  <name>:" at 2-space indent, followed by 4-space-indented key: value pairs.
  String? currentPackage;
  String? currentVersion;
  String? currentSource;
  String? currentUrl;

  for (final line in content.split('\n')) {
    // Top-level package name (2 spaces indent, ends with colon)
    final packageMatch = RegExp(r'^  (\S+):$').firstMatch(line);
    if (packageMatch != null) {
      if (currentPackage != null && currentVersion != null) {
        packages.add(
          _buildEntry(
            currentPackage,
            currentVersion,
            currentSource,
            currentUrl,
          ),
        );
      }
      currentPackage = packageMatch.group(1);
      currentVersion = null;
      currentSource = null;
      currentUrl = null;
      continue;
    }

    if (currentPackage == null) continue;

    final versionMatch = RegExp(r'^    version: "?([^"]+)"?$').firstMatch(line);
    if (versionMatch != null) {
      currentVersion = versionMatch.group(1);
      continue;
    }

    final sourceMatch = RegExp(r'^    source: (\S+)$').firstMatch(line);
    if (sourceMatch != null) {
      currentSource = sourceMatch.group(1);
      continue;
    }

    final urlMatch = RegExp(r'^      url: "?([^"]+)"?$').firstMatch(line);
    if (urlMatch != null) {
      currentUrl = urlMatch.group(1);
      continue;
    }
  }

  // Flush last package
  if (currentPackage != null && currentVersion != null) {
    packages.add(
      _buildEntry(currentPackage, currentVersion, currentSource, currentUrl),
    );
  }

  packages.addAll(_webFonts());
  packages.addAll(_stickerPacks());
  packages.addAll(_hyphenationPatterns());
  packages.addAll(_lensfunDatabase());
  packages.sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));

  final outputDir = Directory('assets');
  if (!outputDir.existsSync()) {
    outputDir.createSync(recursive: true);
  }

  final outputFile = File('assets/sbom_flutter.json');
  outputFile.writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert({'packages': packages}),
  );

  stdout.writeln(
    'Generated assets/sbom_flutter.json with ${packages.length} packages.',
  );
}

/// The Noto fallback fonts web/fonts/ bundles for the web engine (#4216), by
/// directory. All are under the SIL Open Font License 1.1, whose text ships
/// beside them in web/fonts/OFL.txt.
const _webFontFamilies = <String, String>{
  'notocoloremoji': 'Noto Color Emoji',
  'notosanshk': 'Noto Sans HK',
  'notosansjp': 'Noto Sans JP',
  'notosanskr': 'Noto Sans KR',
  'notosanssc': 'Noto Sans SC',
  'notosanssymbols': 'Noto Sans Symbols',
  'notosanssymbols2': 'Noto Sans Symbols 2',
  'notosanstc': 'Noto Sans TC',
};

/// One entry per font family in `web/fonts/<family>/<version>/`. A family with
/// no row in [_webFontFamilies] fails the build, so none ships unlisted.
List<Map<String, dynamic>> _webFonts() {
  final fontsDir = Directory('web/fonts');
  if (!fontsDir.existsSync()) return const [];
  final entries = <Map<String, dynamic>>[];
  for (final family in fontsDir.listSync().whereType<Directory>()) {
    final dir = family.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
    final name = _webFontFamilies[dir];
    if (name == null) {
      stderr.writeln(
        'web/fonts/$dir has no family name in _webFontFamilies '
        '(scripts/generate_flutter_sbom.dart).',
      );
      exit(1);
    }
    for (final version in family.listSync().whereType<Directory>()) {
      entries.add({
        'name': '$name (web font, OFL-1.1)',
        'version': version.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
        'source': 'bundled',
        'url': 'https://fonts.google.com/',
      });
    }
  }
  return entries;
}

/// One entry per chat sticker pack in
/// `packages/quark_widgets/assets/stickers/<pack>/` (#4410), each with the
/// license its `LICENSE.txt` names. A pack with no row here fails the build,
/// so none ships unlisted.
const _stickerPackLicenses = <String, String>{'quark': 'MIT-0'};

List<Map<String, dynamic>> _stickerPacks() {
  final packsDir = Directory('packages/quark_widgets/assets/stickers');
  if (!packsDir.existsSync()) return const [];
  final entries = <Map<String, dynamic>>[];
  for (final pack in packsDir.listSync().whereType<Directory>()) {
    final dir = pack.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
    final license = _stickerPackLicenses[dir];
    if (license == null) {
      stderr.writeln(
        'stickers/$dir has no license in _stickerPackLicenses '
        '(scripts/generate_flutter_sbom.dart).',
      );
      exit(1);
    }
    entries.add({
      'name': '$dir sticker pack (bundled art, $license)',
      'version': '1',
      'source': 'bundled',
      'url':
          'https://github.com/autobutler-org/quark/tree/main/'
          'packages/quark_widgets/assets/stickers/$dir',
    });
  }
  return entries;
}

/// Audited permissive `hyph-utf8` hyphenation pattern files bundled in
/// `packages/quark_hyphenation/assets/patterns/` (#4858). Every `.pat.txt`
/// file must be listed here with its verified upstream license so none ships
/// unaudited.
const _hyphenationPatternLicenses = <String, String>{
  'da': 'MIT',
  'de-1996': 'MIT',
  'en-gb': 'MIT',
  'en-us': 'All-Permissive',
  'es': 'MIT',
  'fi': 'Permissive',
  'fr': 'MIT',
  'it': 'MIT',
  'nb': 'All-Permissive',
  'nl': 'MIT',
  'pl': 'MIT',
  'pt': 'BSD-3-Clause',
  'uk': 'MIT',
};

List<Map<String, dynamic>> _hyphenationPatterns() {
  final dir = Directory('packages/quark_hyphenation/assets/patterns');
  if (!dir.existsSync()) return const [];
  final entries = <Map<String, dynamic>>[];
  for (final file in dir.listSync().whereType<File>()) {
    final name = file.uri.pathSegments.last;
    if (!name.endsWith('.pat.txt')) continue;
    final tag = name.substring(0, name.length - '.pat.txt'.length);
    final license = _hyphenationPatternLicenses[tag];
    if (license == null) {
      stderr.writeln(
        'packages/quark_hyphenation/assets/patterns/$name has no license in '
        '_hyphenationPatternLicenses (scripts/generate_flutter_sbom.dart).',
      );
      exit(1);
    }
    entries.add({
      'name': 'hyph-utf8 $tag hyphenation patterns ($license)',
      'version': 'hyph-utf8',
      'source': 'bundled',
      'url': 'https://github.com/hyphenation/tex-hyphen',
    });
  }
  return entries;
}

/// The external lensfun XML lens database shipped beside the Quark binary
/// (#4510), licensed under CC-BY-SA 3.0.
List<Map<String, dynamic>> _lensfunDatabase() {
  final timestampFile = File('data/lensfun/timestamp.txt');
  if (!timestampFile.existsSync()) return const [];
  final version = timestampFile.readAsStringSync().trim();
  return [
    {
      'name': 'lensfun lens database (CC-BY-SA-3.0)',
      'version': version.isEmpty ? 'unknown' : version,
      'source': 'external',
      'url': 'https://lensfun.github.io/',
    },
  ];
}

Map<String, dynamic> _buildEntry(
  String name,
  String? version,
  String? source,
  String? url,
) {
  final entry = <String, dynamic>{
    'name': name,
    'version': version ?? 'unknown',
    'source': source ?? 'unknown',
  };
  if (url != null) {
    entry['url'] = url;
  } else if (source == 'hosted') {
    entry['url'] = 'https://pub.dev/packages/$name';
  }
  return entry;
}
