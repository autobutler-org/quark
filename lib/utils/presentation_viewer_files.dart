import 'package:quark/utils/file_kind.dart';

/// The extensions the read-only presentation viewer opens: PowerPoint files
/// (`.pptx`, `.pptm`, `.ppsx`).
///
/// `.odp` is classified as [FileKind.slideshow] (#3275) but intentionally left
/// out here while `GET /api/v0/previews/slides` only accepts OOXML PowerPoint
/// files (#3274); leaving it out routes `.odp` safely to `GenericFileViewerPage`
/// where `GET /api/v0/previews/properties` reads ODF `meta.xml`. Legacy binary
/// `.ppt` has no reader and stays on the generic file viewer.
const presentationViewerExtensions = {'.pptx', '.pptm', '.ppsx'};

/// Whether the file called [name] opens in the read-only presentation viewer
/// (#3268).
bool opensInPresentationViewer(String name) =>
    presentationViewerExtensions.contains(fileExtension(name));
