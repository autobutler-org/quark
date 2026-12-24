import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/image_viewer/image_viewer_more_menu.dart';

/// #3436: the viewer's menu copies the photo to the clipboard, apart from
/// duplicating it on the Quark.
void main() {
  ImageViewerMoreMenu menu({
    required List<String> events,
    String? relPath = 'Photos/beach.jpg',
    String? copyUnavailableReason,
    ({String label, VoidCallback onSelected})? otherFormatDownload,
    ({String label, VoidCallback onSelected})? locationDownload,
    VoidCallback? onExportClip,
    VoidCallback? onChooseKeyPhoto,
    bool keyPhotoUnavailable = false,
    VoidCallback? onSaveToPhone,
    VoidCallback? onDevelopRaw,
    VoidCallback? onAdjust,
    VoidCallback? onFixGeometry,
    VoidCallback? onRetouch,
    VoidCallback? onMarkup,
    VoidCallback? onCopyEdits,
    VoidCallback? onExport,
    bool archived = false,
    bool isPrivate = false,
    VoidCallback? onToggleArchived,
    VoidCallback? onTogglePrivate,
    bool inSharedLibrary = false,
    VoidCallback? onToggleSharedLibrary,
  }) => ImageViewerMoreMenu(
    includeBarActions: false,
    relPath: relPath,
    sourceAlbum: null,
    onRotate: () {},
    onDownload: () {},
    onAddToAlbum: () {},
    onRemoveFromAlbum: () {},
    onCopy: () => events.add('copy'),
    copyUnavailableReason: copyUnavailableReason,
    onDuplicate: () => events.add('duplicate'),
    onShare: () {},
    onDelete: () {},
    otherFormatDownload: otherFormatDownload,
    locationDownload: locationDownload,
    onExportClip: onExportClip,
    onChooseKeyPhoto: onChooseKeyPhoto,
    keyPhotoUnavailable: keyPhotoUnavailable,
    onSaveToPhone: onSaveToPhone,
    onDevelopRaw: onDevelopRaw,
    onAdjust: onAdjust,
    onFixGeometry: onFixGeometry,
    onRetouch: onRetouch,
    onMarkup: onMarkup,
    onCopyEdits: onCopyEdits,
    onExport: onExport,
    archived: archived,
    isPrivate: isPrivate,
    onToggleArchived: onToggleArchived,
    onTogglePrivate: onTogglePrivate,
    inSharedLibrary: inSharedLibrary,
    onToggleSharedLibrary: onToggleSharedLibrary,
  );

  QuarkMenuEntry entryOf(ImageViewerMoreMenu m, String id) =>
      m.entries.firstWhere((e) => e.key == ValueKey('image_viewer_more_$id'));

  test('offers Copy and Duplicate, each running its own', () {
    final events = <String>[];
    final m = menu(events: events);

    final copy = entryOf(m, 'copy');
    final duplicate = entryOf(m, 'duplicate');
    expect(copy.label, 'Copy');
    expect(duplicate.label, 'Duplicate');

    copy.onSelected!();
    duplicate.onSelected!();
    expect(events, ['copy', 'duplicate']);
  });

  test('moves the photo into the shared library, or back out (#4181)', () {
    final events = <String>[];
    void toggle() => events.add('toggle');

    final add = entryOf(
      menu(events: events, onToggleSharedLibrary: toggle),
      'shared_library',
    );
    expect(add.label, 'Add to shared library');
    add.onSelected!();
    expect(events, ['toggle']);
    expect(
      entryOf(
        menu(
          events: events,
          inSharedLibrary: true,
          onToggleSharedLibrary: toggle,
        ),
        'shared_library',
      ).label,
      'Remove from shared library',
    );
    expect(
      menu(events: events).entries.map((entry) => entry.key),
      isNot(contains(const ValueKey('image_viewer_more_shared_library'))),
    );
  });

  test('offers Export… for a photo on the Quark (#4209)', () {
    final events = <String>[];
    final m = menu(events: events, onExport: () => events.add('export'));

    final export = entryOf(m, 'export');
    expect(export.label, 'Export…');
    export.onSelected!();
    expect(events, ['export']);
    expect(
      menu(events: events).entries.map((e) => e.key),
      isNot(contains(const ValueKey('image_viewer_more_export'))),
    );
  });

  test('offers Develop RAW only when onDevelopRaw is provided (#4208)', () {
    final events = <String>[];
    final m = menu(
      events: events,
      onDevelopRaw: () => events.add('raw_develop'),
    );

    final develop = entryOf(m, 'raw_develop');
    expect(develop.label, 'Develop RAW');
    develop.onSelected!();
    expect(events, ['raw_develop']);
    expect(
      menu(events: events).entries.map((e) => e.key),
      isNot(contains(const ValueKey('image_viewer_more_raw_develop'))),
    );
  });

  test('disables Copy where the clipboard takes no image', () {
    final m = menu(
      events: <String>[],
      copyUnavailableReason: 'Copying a photo works in the web app for now',
    );

    expect(entryOf(m, 'copy').onSelected, isNull);
    expect(entryOf(m, 'duplicate').onSelected, isNotNull);
  });

  test('offers Save to phone only where the app passes it (#4167)', () {
    final events = <String>[];
    final m = menu(events: events, onSaveToPhone: () => events.add('save'));

    final save = entryOf(m, 'save_to_phone');
    expect(save.label, 'Save to phone');
    save.onSelected!();
    expect(events, ['save']);

    expect(
      menu(events: events).entries.map((e) => e.key),
      isNot(contains(const ValueKey('image_viewer_more_save_to_phone'))),
    );
    expect(
      menu(events: events, relPath: null, onSaveToPhone: () {}).entries,
      isEmpty,
    );
  });

  test('offers Adjust light and color where the viewer passes it (#4204)', () {
    final events = <String>[];
    final m = menu(events: events, onAdjust: () => events.add('adjust'));

    final adjust = entryOf(m, 'adjust');
    expect(adjust.label, 'Adjust light and color');
    adjust.onSelected!();
    expect(events, ['adjust']);

    expect(
      menu(events: events).entries.map((e) => e.key),
      isNot(contains(const ValueKey('image_viewer_more_adjust'))),
    );
  });

  test('a device photo has neither', () {
    final m = menu(events: <String>[], relPath: null);

    expect(m.entries, isEmpty);
  });

  test('Slideshow plays from the open photo, including one on this phone', () {
    final events = <String>[];
    final m = ImageViewerMoreMenu(
      includeBarActions: false,
      relPath: null,
      sourceAlbum: null,
      onRotate: () {},
      onDownload: () {},
      onAddToAlbum: () {},
      onRemoveFromAlbum: () {},
      onCopy: () {},
      copyUnavailableReason: null,
      onDuplicate: () {},
      onShare: () {},
      onDelete: () {},
      onSlideshow: () => events.add('slideshow'),
    );

    expect(m.isEmpty, isFalse);
    final slideshow = entryOf(m, 'slideshow');
    expect(slideshow.label, 'Slideshow');
    slideshow.onSelected!();
    expect(events, ['slideshow']);
  });

  test('a HEIC photo offers the other format under its label (#4188)', () {
    final events = <String>[];
    final m = menu(
      events: events,
      relPath: 'Photos/IMG_0001.HEIC',
      otherFormatDownload: (
        label: 'Download as HEIC',
        onSelected: () => events.add('download_other_format'),
      ),
    );

    final other = entryOf(m, 'download_other_format');
    expect(other.label, 'Download as HEIC');
    other.onSelected!();
    expect(events, ['download_other_format']);
  });

  test('offers the other location choice for one download (#4496)', () {
    final events = <String>[];
    final m = menu(
      events: events,
      locationDownload: (
        label: 'Download with location',
        onSelected: () => events.add('download_location'),
      ),
    );

    final entry = entryOf(m, 'download_location');
    expect(entry.label, 'Download with location');
    entry.onSelected!();
    expect(events, ['download_location']);
    expect(
      menu(events: events).entries.where(
        (e) => e.key == const ValueKey('image_viewer_more_download_location'),
      ),
      isEmpty,
    );
  });

  test('without another format there is no such entry (#4188)', () {
    final m = menu(events: <String>[]);

    expect(
      m.entries.where(
        (e) =>
            e.key == const ValueKey('image_viewer_more_download_other_format'),
      ),
      isEmpty,
    );
  });

  test('a photo paired with a clip offers Export clip (#3571)', () {
    final events = <String>[];
    final m = menu(events: events, onExportClip: () => events.add('export'));

    final export = entryOf(m, 'export_clip');
    expect(export.label, 'Export clip…');
    export.onSelected!();
    expect(events, ['export']);
  });

  test('a Live Photo offers Choose key photo (#4159)', () {
    final events = <String>[];
    final entry = entryOf(
      menu(events: events, onChooseKeyPhoto: () => events.add('key')),
      'key_photo',
    );
    expect(entry.label, 'Choose key photo');
    entry.onSelected!();
    expect(events, ['key']);
  });

  test('Choose key photo is disabled while the clip cannot be read', () {
    final entry = entryOf(
      menu(
        events: <String>[],
        onChooseKeyPhoto: () {},
        keyPhotoUnavailable: true,
      ),
      'key_photo',
    );
    expect(entry.onSelected, isNull);
  });

  test('a photo with no clip has no Choose key photo', () {
    expect(
      menu(events: <String>[]).entries.where(
        (e) => e.key == const ValueKey('image_viewer_more_key_photo'),
      ),
      isEmpty,
    );
  });

  test('a photo with no clip has no Export clip', () {
    final m = menu(events: <String>[]);

    expect(
      m.entries.where(
        (e) => e.key == const ValueKey('image_viewer_more_export_clip'),
      ),
      isEmpty,
    );
  });

  test('a photo on the Quark offers Retouch (#4207, #4512)', () {
    final events = <String>[];
    final entry = entryOf(
      menu(events: events, onRetouch: () => events.add('retouch')),
      'retouch',
    );
    expect(entry.label, 'Retouch');
    entry.onSelected!();
    expect(events, ['retouch']);
    expect(
      menu(events: events).entries.where(
        (e) => e.key == const ValueKey('image_viewer_more_retouch'),
      ),
      isEmpty,
    );
  });

  test('a photo on the Quark offers Markup (#4196)', () {
    final events = <String>[];
    final entry = entryOf(
      menu(events: events, onMarkup: () => events.add('markup')),
      'markup',
    );
    expect(entry.label, 'Markup');
    entry.onSelected!();
    expect(events, ['markup']);
    expect(
      menu(events: events).entries.where(
        (e) => e.key == const ValueKey('image_viewer_more_markup'),
      ),
      isEmpty,
    );
  });

  test('a photo an adjust save went over offers Copy edits (#4656)', () {
    final events = <String>[];
    final entry = entryOf(
      menu(events: events, onCopyEdits: () => events.add('copy_edits')),
      'copy_edits',
    );
    expect(entry.label, 'Copy edits');
    entry.onSelected!();
    expect(events, ['copy_edits']);
    expect(
      menu(events: events).entries.where(
        (e) => e.key == const ValueKey('image_viewer_more_copy_edits'),
      ),
      isEmpty,
    );
  });

  test('offers the perspective and lens editor when given one (#4206)', () {
    final events = <String>[];
    final m = menu(events: events, onFixGeometry: () => events.add('fix'));
    final fix = entryOf(m, 'geometry');
    expect(fix.label, 'Fix perspective and lens');
    fix.onSelected!();
    expect(events, ['fix']);

    expect(
      menu(events: events).entries.where(
        (e) => e.key == const ValueKey('image_viewer_more_geometry'),
      ),
      isEmpty,
    );
  });

  // #4487: the account's own marks, worded from the photo's metadata.
  test('offers Archive and Move to private on an unmarked photo', () {
    final events = <String>[];
    final m = menu(
      events: events,
      onToggleArchived: () => events.add('archive'),
      onTogglePrivate: () => events.add('private'),
    );

    expect(entryOf(m, 'archive').label, 'Archive');
    expect(entryOf(m, 'private').label, 'Move to private');
    entryOf(m, 'archive').onSelected!();
    entryOf(m, 'private').onSelected!();
    expect(events, ['archive', 'private']);
  });

  test('offers Unarchive and Remove from private once marked', () {
    final m = menu(
      events: <String>[],
      archived: true,
      isPrivate: true,
      onToggleArchived: () {},
      onTogglePrivate: () {},
    );

    expect(entryOf(m, 'archive').label, 'Unarchive');
    expect(entryOf(m, 'private').label, 'Remove from private');
  });

  test('leaves both out until the metadata says which applies', () {
    final m = menu(events: <String>[]);

    expect(
      m.entries.where(
        (e) =>
            e.key == const ValueKey('image_viewer_more_archive') ||
            e.key == const ValueKey('image_viewer_more_private'),
      ),
      isEmpty,
    );
  });
}
