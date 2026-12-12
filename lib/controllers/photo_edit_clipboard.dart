import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The adjustments **Copy edits** copied (#4197), for **Paste edits** in
/// another photo's editor or onto a selection, or null before anything is
/// copied.
///
/// It holds light, color, levels and curves only, never crop, geometry,
/// retouch or markup, and it lasts as long as the app does. A saved photo
/// does not remember the adjustments that made it (the edit is the rendered
/// file, #4163), so this is the one place they are kept between photos.
class PhotoEditClipboard extends ValueNotifier<PhotoAdjustments?> {
  /// An empty clipboard. The app uses [instance]; a test makes its own.
  PhotoEditClipboard() : super(null);

  /// The app's clipboard.
  static final PhotoEditClipboard instance = PhotoEditClipboard();

  /// Copies [adjustments]. Ones that change nothing empty the clipboard.
  void copy(PhotoAdjustments adjustments) =>
      value = adjustments.isIdentity ? null : adjustments;
}
