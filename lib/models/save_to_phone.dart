/// Models for Save to phone (#4167): a file on the Quark to put in the
/// phone's photo library, what the Quark says about it, the file handed to
/// the library, and how a run ended for each file.
library;

/// One photo or video on the Quark to save to the phone.
class SaveToPhoneItem {
  /// Creates an item.
  const SaveToPhoneItem({
    required this.serial,
    required this.path,
    this.size,
    this.takenAt,
  });

  /// The storage device: `''` for built-in storage, or a drive's serial.
  final String serial;

  /// The file's path on that device, as the files API spells it.
  final String path;

  /// The file's size in bytes, when the listing that found it said.
  final int? size;

  /// When the photo was taken, when the listing that found it said.
  final DateTime? takenAt;

  /// The file's name, the last part of [path].
  String get name => path.split('/').last;

  /// What tells two items apart: the device and the path.
  (String, String) get key => (serial, path);
}

/// What the Quark says about an item before it is saved: what the phone
/// compares against, and a Live Photo's video.
class SaveToPhoneDetails {
  /// Creates the details.
  const SaveToPhoneDetails({this.size, this.takenAt, this.liveVideoPath});

  /// The file's size in bytes, or null when unknown.
  final int? size;

  /// When the photo was taken, from its EXIF data, or null when unknown.
  final DateTime? takenAt;

  /// The path of a Live Photo's video beside the still, on the same device,
  /// or null when the photo is not one.
  final String? liveVideoPath;
}

/// A file downloaded for the photo library, named as it is on the Quark so
/// the library can tell its format.
class PhoneGalleryFile {
  /// Creates the file.
  const PhoneGalleryFile({required this.path, required this.delete});

  /// Where the file sits on the phone, in a temporary folder.
  final String path;

  /// Removes the temporary file. Never touches the photo library.
  final Future<void> Function() delete;
}

/// One asset to add to the photo library.
class PhoneGallerySave {
  /// Creates the request.
  const PhoneGallerySave({
    required this.file,
    required this.name,
    this.takenAt,
    this.liveVideo,
    this.liveVideoName,
  });

  /// The photo, or the video, to add.
  final PhoneGalleryFile file;

  /// Its name on the Quark, extension included.
  final String name;

  /// When it was taken, which becomes the asset's creation date. The EXIF
  /// inside the file is left as it is.
  final DateTime? takenAt;

  /// A Live Photo's video, saved with [file] as one Live Photo on iOS.
  final PhoneGalleryFile? liveVideo;

  /// [liveVideo]'s name on the Quark.
  final String? liveVideoName;
}

/// Where a Save to phone run stands.
enum SaveToPhonePhase {
  /// Nothing has started.
  idle,

  /// Asking for permission and finding the files.
  preparing,

  /// Saving files.
  running,

  /// The phone does not let the app add to the photo library.
  needsAccess,

  /// The files could not be listed, so nothing was saved.
  failed,

  /// Every file was tried.
  finished,

  /// The user canceled. Files already saved stay saved.
  canceled,
}

/// A file that could not be saved, and why, in the user's words.
class SaveToPhoneFailure {
  /// Creates the failure.
  const SaveToPhoneFailure({required this.name, required this.reason});

  /// The file's name.
  final String name;

  /// Why, from `Errors`.
  final String reason;
}
