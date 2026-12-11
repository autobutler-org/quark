/// Renders the thumbnail a photo or video carries with it when it is uploaded
/// (#2379), with the platform's own decoders, so the Quark never has to decode
/// H.264, HEVC or HEIC itself: a JPEG with a long edge of 400, rotation
/// applied. The same decoders turn a HEIC into a full-size JPEG for
/// "Download as JPEG" (#4188), and render a HEIC's or a video's screen-sized
/// preview (#4470): a JPEG, long edge at most 2048, never enlarged, which the
/// Quark serves as the file's preview because it cannot make one itself.
///
/// Every function here returns null rather than throwing when it cannot
/// render: the file uploads either way, and one without a thumbnail gets
/// whatever the Quark can make of it, as from an older client.
///
/// The web renders with the browser (`createImageBitmap` for photos, a
/// `<video>` element for video). iOS and Android render with the platform
/// decoders through `fc_native_video_thumbnail` and `flutter_image_compress`,
/// which only the native build imports. Linux renders video with libmpv, the
/// player the app plays video with (#3421); other desktop files render nothing.
library;

import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:http/http.dart' as http;
import 'package:quark/services/client_thumbnails_io.dart'
    if (dart.library.js_interop) 'package:quark/services/client_thumbnails_web.dart'
    as platform;

/// The thumbnail of the file [name] whose bytes are already in memory.
Future<Uint8List?> renderThumbnailFromBytes(String name, Uint8List bytes) =>
    platform.renderThumbnailFromBytesPlatform(name, bytes);

/// The preview of the HEIC or video [name] whose bytes are already in
/// memory. Null for any other file, and where the platform cannot decode it.
Future<Uint8List?> renderPreviewFromBytes(String name, Uint8List bytes) =>
    platform.renderPreviewFromBytesPlatform(name, bytes);

/// The preview of the HEIC or video [name] on disk at [path], on iOS and
/// Android. The web has no paths, and the desktop renders none.
Future<Uint8List?> renderPreviewFromPath(String name, String path) =>
    platform.renderPreviewFromPathPlatform(name, path);

/// The preview of the video [name] streamed from [url], which carries its
/// own authentication, as for [renderVideoThumbnailFromUrl].
Future<Uint8List?> renderVideoPreviewFromUrl(String name, Uri url) =>
    platform.renderVideoPreviewFromUrlPlatform(name, url);

/// The image [name], whose bytes are [bytes], as a full-size JPEG with its
/// EXIF rotation applied (#4188), for "Download as JPEG". The JPEG carries
/// no metadata of its own; `jpegWithExif` adds it back. Null when this
/// device cannot decode the image: desktop, or a browser without HEIC.
Future<Uint8List?> convertImageToJpeg(String name, Uint8List bytes) =>
    platform.convertImageToJpegPlatform(name, bytes);

/// Whether [convertImageToJpeg] can work here at all. A browser may still
/// fail on a format it lacks; desktop never converts.
bool get canConvertImageToJpeg => platform.canConvertImageToJpegPlatform;

/// The thumbnail of the file [name] on disk at [path]. The web has no paths
/// and renders nothing here.
Future<Uint8List?> renderThumbnailFromPath(String name, String path) =>
    platform.renderThumbnailFromPathPlatform(name, path);

/// The thumbnail of the video [name] streamed from [url], which must carry
/// its own authentication (`FilesService.constructMediaUrl`). Only as much of
/// the video as the frame needs is read, through range requests. Anything
/// but a video renders nothing.
Future<Uint8List?> renderVideoThumbnailFromUrl(String name, Uri url) =>
    platform.renderVideoThumbnailFromUrlPlatform(name, url);

/// The thumbnail of a file that arrived by drag and drop.
Future<Uint8List?> renderDroppedFileThumbnail(DropItemFile file) =>
    platform.renderDroppedFileThumbnailPlatform(file);

/// The multipart part that carries [thumbnail] after the file named
/// [fileName] in an upload. The Quark pairs it to its file by this filename,
/// so it must come after the file it belongs to.
http.MultipartFile thumbnailPart(String fileName, Uint8List thumbnail) =>
    http.MultipartFile.fromBytes('thumbnail', thumbnail, filename: fileName);

/// The multipart part that carries [preview] after the file named
/// [fileName] in an upload (#4470), paired to it by filename like
/// [thumbnailPart].
http.MultipartFile previewPart(String fileName, Uint8List preview) =>
    http.MultipartFile.fromBytes('preview', preview, filename: fileName);
