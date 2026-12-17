import 'package:quark/utils/file_kind.dart';

/// The extensions the read-only presentation viewer opens: PowerPoint files
/// (`.pptx`, `.pptm`, `.ppsx`). Legacy binary `.ppt` has no reader and stays
/// on the generic file viewer.
const presentationViewerExtensions = {'.pptx', '.pptm', '.ppsx'};

/// Whether the file called [name] opens in the read-only presentation viewer
/// (#3268).
bool opensInPresentationViewer(String name) =>
    presentationViewerExtensions.contains(fileExtension(name));
