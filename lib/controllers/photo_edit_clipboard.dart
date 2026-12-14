import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The adjustments **Copy edits** copied (#4197), for **Paste edits** in
/// another photo's editor or onto a selection, or null before anything is
/// copied.
///
/// It holds light, color, levels and curves only, never crop, geometry,
/// retouch or markup, and it lasts as long as the app does. It is filled from
/// an open editor, or from the viewer for a photo an adjust save went over,
/// whose adjustments the Quark keeps beside it (#4656), so a reload loses
/// the clipboard but not the edits.
class PhotoEditClipboard extends ValueNotifier<PhotoAdjustments?> {
  /// An empty clipboard. The app uses [instance]; a test makes its own.
  PhotoEditClipboard() : super(null);

  /// The app's clipboard.
  static final PhotoEditClipboard instance = PhotoEditClipboard();

  /// What the app says once edits are copied, from the editor or the viewer.
  static const copiedMessage =
      'Copied the edits. Paste them in another photo, or select photos and '
      'choose Paste edits.';

  /// Copies [adjustments]. Ones that change nothing empty the clipboard.
  void copy(PhotoAdjustments adjustments) =>
      value = adjustments.isIdentity ? null : adjustments;
}
