import 'dart:typed_data';

/// The non-web build's stand-in for a browser download of bytes. Nothing
/// calls it there, since a download streams to a file, so like the rest of
/// this file it throws: an answer would read as a file that was saved (#5906).
Future<String?> saveBytesForDownload(Uint8List data, String fileName) async =>
    throw _noBrowser();

/// Never called off the web.
Future<String?> saveUrlForDownload(Uri url, String fileName) async =>
    throw _noBrowser();

/// Never called off the web.
Future<String?> submitFormForDownload(
  Uri action,
  Map<String, String> fields,
) async => throw _noBrowser();

/// Never called off the web.
Future<String> holdAsBlob(Stream<List<int>> body) async => throw _noBrowser();

/// Never called off the web.
void releaseBlob(String url) => throw _noBrowser();

UnsupportedError _noBrowser() =>
    UnsupportedError('Only a browser downloads this way');
