import 'package:material_ui/material_ui.dart';
import 'package:quark/services/book_reader_service.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A picture inside a book (#4842), fetched from the Quark's
/// `GET /api/v0/books/part`, which serves only PNG, JPEG, GIF and WebP out of
/// the book. The request is signed in with the session's headers, so it
/// works on every platform.
///
/// One the Quark refuses or this device cannot decode shows its alt text.
class BookReaderPicture extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Image.network(
      BookReaderService.partUrl(
        filePath,
        image.part ?? '',
        serial: serial,
      ).toString(),
      headers: BookReaderService.pictureHeaders,
      semanticLabel: image.alt.trim().isEmpty ? 'Picture' : image.alt.trim(),
      fit: BoxFit.contain,
      errorBuilder: (context, error, stack) => Text(
        image.alt.isEmpty ? 'Picture not shown' : image.alt,
        style: TextStyle(color: tokens.mutedForeground),
      ),
    );
  }
}
