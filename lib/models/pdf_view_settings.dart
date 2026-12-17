import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// How a person likes PDFs laid out on one screen orientation (#4903): the
/// [mode], the page [fit], and in two-page mode whether the cover stands
/// alone.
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
  /// scrolls a page-wide column as the PDF reader always has.
  const PdfViewSettings({
    this.mode = PdfViewMode.scrolling,
    this.fit = PdfPageFit.pageWidth,
    this.coverAlone = true,
  });

  /// Reads settings stored by [toJson].
  factory PdfViewSettings.fromJson(Map<String, Object?> json) {
    const defaults = PdfViewSettings();
    final mode = json['mode'];
    final fit = json['fit'];
    final cover = json['coverAlone'];
    return PdfViewSettings(
      mode: mode is String
          ? PdfViewMode.values.asNameMap()[mode] ?? defaults.mode
          : defaults.mode,
      fit: fit is String
          ? PdfPageFit.values.asNameMap()[fit] ?? defaults.fit
          : defaults.fit,
      coverAlone: cover is bool ? cover : defaults.coverAlone,
    );
  }

  /// How the pages are laid out.
  final PdfViewMode mode;

  /// How a page is sized to the screen.
  final PdfPageFit fit;

  /// Whether the first page stands alone in [PdfViewMode.twoPages].
  final bool coverAlone;

  /// These settings as JSON, for [PdfViewSettings.fromJson].
  Map<String, Object?> toJson() => {
    'mode': mode.name,
    'fit': fit.name,
    'coverAlone': coverAlone,
  };

  /// A copy with the fields given changed.
  PdfViewSettings copyWith({
    PdfViewMode? mode,
    PdfPageFit? fit,
    bool? coverAlone,
  }) => PdfViewSettings(
    mode: mode ?? this.mode,
    fit: fit ?? this.fit,
    coverAlone: coverAlone ?? this.coverAlone,
  );

  @override
  bool operator ==(Object other) =>
      other is PdfViewSettings &&
      other.mode == mode &&
      other.fit == fit &&
      other.coverAlone == coverAlone;

  @override
  int get hashCode => Object.hash(mode, fit, coverAlone);
}
