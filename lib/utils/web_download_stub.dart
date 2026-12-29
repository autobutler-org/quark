import 'dart:typed_data';

/// The non-web build's stand-in for a browser download of bytes. It saves nothing and returns null, as does
/// [saveUrlForDownload].
Future<String?> saveBytesForDownload(Uint8List data, String fileName) async {
  return null;
}

Future<String?> saveUrlForDownload(Uri url, String fileName) async {
  return null;
}

Future<String?> submitFormForDownload(
  Uri action,
  Map<String, String> fields,
) async {
  return null;
}

/// Never called off the web, where a download streams to a file.
Future<String> holdAsBlob(Stream<List<int>> body) =>
    throw UnsupportedError('Only a browser has blobs');

/// Never called off the web.
void releaseBlob(String url) {}
