import 'package:quark/models/save_to_phone.dart';
import 'package:quark/services/phone_gallery.dart';

/// The web has no photo library to add to.
Future<bool> requestGalleryAddAccess() async => false;

/// The web has no photo library to read.
Future<PhoneGalleryIndex> openGalleryIndex() async =>
    const EmptyPhoneGalleryIndex();

/// The web saves through the browser's Download instead.
Future<PhoneGalleryFile> downloadForGallery(
  String serial,
  String path,
  String name,
) => throw UnsupportedError('No photo library on this platform');

/// The web has no files to hash.
Future<String> sha256OfFile(String path) =>
    throw UnsupportedError('No files on this platform');

/// The web has no photo library to add to.
Future<String> saveToGallery(PhoneGallerySave save) =>
    throw UnsupportedError('No photo library on this platform');
