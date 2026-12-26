import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_offline_controller.dart';
import 'package:quark/services/book_reader_service.dart';
import 'package:quark/utils/book_offline_media.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A picture inside a book (#4842): reads the saved local copy when the book
/// is kept on this device (#4920), otherwise fetches from the Quark's
/// `GET /api/v1/books/part`, which serves only PNG, JPEG, GIF and WebP out of
/// the book.
///
/// One the Quark refuses or this device cannot decode shows its alt text.
class BookReaderPicture extends StatefulWidget {
  /// The picture block; its `part` names the picture inside the book.
  final QuarkDocumentImage image;

  /// The book's files-relative path.
  final String filePath;

  /// The drive the book is on, null for the internal drive.
  final String? serial;

  const BookReaderPicture({
    required this.image,
    required this.filePath,
    this.serial,
    super.key,
  });

  @override
  State<BookReaderPicture> createState() => _BookReaderPictureState();
}

class _BookReaderPictureState extends State<BookReaderPicture> {
  late Future<String?> _localPath = _resolveLocal();

  Future<String?> _resolveLocal() {
    final part = widget.image.part ?? '';
    if (part.isEmpty ||
        !BookOfflineController.instance.isSaved(
          widget.filePath,
          serial: widget.serial,
        )) {
      return Future.value(null);
    }
    return BookOfflineController.instance.resolvePartPath(
      widget.filePath,
      part,
      serial: widget.serial,
    );
  }

  @override
  void didUpdateWidget(BookReaderPicture oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filePath != widget.filePath ||
        oldWidget.serial != widget.serial ||
        oldWidget.image.part != widget.image.part) {
      _localPath = _resolveLocal();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final label = widget.image.alt.trim().isEmpty
        ? 'Picture'
        : widget.image.alt.trim();
    Widget fallback(BuildContext context, Object error, StackTrace? stack) =>
        Text(
          widget.image.alt.isEmpty ? 'Picture not shown' : widget.image.alt,
          style: TextStyle(color: tokens.mutedForeground),
        );

    return FutureBuilder<String?>(
      future: _localPath,
      builder: (context, snapshot) {
        final localProvider = bookOfflineFileImage(snapshot.data);
        if (localProvider != null) {
          return Image(
            image: localProvider,
            semanticLabel: label,
            fit: BoxFit.contain,
            errorBuilder: fallback,
          );
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const SizedBox.shrink();
        }
        return Image.network(
          BookReaderService.partUrl(
            widget.filePath,
            widget.image.part ?? '',
            serial: widget.serial,
          ).toString(),
          headers: BookReaderService.pictureHeaders,
          semanticLabel: label,
          fit: BoxFit.contain,
          errorBuilder: fallback,
        );
      },
    );
  }
}
