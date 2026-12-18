import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// How a person likes PDFs displayed on one screen orientation (#4903, #4904):
/// the [mode], the page [fit], in two-page mode whether the cover stands
/// alone, the [pageColor] tint, and whether [trimMargins] zooms past empty
/// white borders.
///
/// Kept on this device through `AppSettings.pdfViewSettings`, once for
/// upright and once for sideways, and never sent to the Quark. A value
/// stored before a field existed, or one that cannot be read, takes its
/// default.
///
/// ```dart
/// final paged = settings.copyWith(mode: PdfViewMode.onePage);
/// ```
@immutable
class PdfViewSettings {
  /// Creates view settings; anything left out takes its default, which
  /// scrolls an untrimmed, original-color page-wide column as the PDF reader
  /// always has.
  const PdfViewSettings({
    this.mode = PdfViewMode.scrolling,
    this.fit = PdfPageFit.pageWidth,
    this.coverAlone = true,
    this.pageColor = PdfPageColor.original,
    this.trimMargins = false,
  });

  /// Reads settings stored by [toJson].
  factory PdfViewSettings.fromJson(Map<String, Object?> json) {
    const defaults = PdfViewSettings();
    final mode = json['mode'];
    final fit = json['fit'];
    final cover = json['coverAlone'];
    final color = json['pageColor'];
    final trim = json['trimMargins'];
    return PdfViewSettings(
      mode: mode is String
          ? PdfViewMode.values.asNameMap()[mode] ?? defaults.mode
          : defaults.mode,
      fit: fit is String
          ? PdfPageFit.values.asNameMap()[fit] ?? defaults.fit
          : defaults.fit,
      coverAlone: cover is bool ? cover : defaults.coverAlone,
      pageColor: color is String
          ? PdfPageColor.values.asNameMap()[color] ?? defaults.pageColor
          : defaults.pageColor,
      trimMargins: trim is bool ? trim : defaults.trimMargins,
    );
  }

  /// How the pages are laid out.
  final PdfViewMode mode;

  /// How a page is sized to the screen.
  final PdfPageFit fit;

  /// Whether the first page stands alone in [PdfViewMode.twoPages].
  final bool coverAlone;

  /// The color tint drawn over the PDF pages.
  final PdfPageColor pageColor;

  /// Whether empty white margins are trimmed so text fills the screen.
  final bool trimMargins;

  /// These settings as JSON, for [PdfViewSettings.fromJson].
  Map<String, Object?> toJson() => {
    'mode': mode.name,
    'fit': fit.name,
    'coverAlone': coverAlone,
    'pageColor': pageColor.name,
    'trimMargins': trimMargins,
  };

  /// A copy with the fields given changed.
  PdfViewSettings copyWith({
    PdfViewMode? mode,
    PdfPageFit? fit,
    bool? coverAlone,
    PdfPageColor? pageColor,
    bool? trimMargins,
  }) => PdfViewSettings(
    mode: mode ?? this.mode,
    fit: fit ?? this.fit,
    coverAlone: coverAlone ?? this.coverAlone,
    pageColor: pageColor ?? this.pageColor,
    trimMargins: trimMargins ?? this.trimMargins,
  );

  @override
  bool operator ==(Object other) =>
      other is PdfViewSettings &&
      other.mode == mode &&
      other.fit == fit &&
      other.coverAlone == coverAlone &&
      other.pageColor == pageColor &&
      other.trimMargins == trimMargins;

  @override
  int get hashCode =>
      Object.hash(mode, fit, coverAlone, pageColor, trimMargins);
}
