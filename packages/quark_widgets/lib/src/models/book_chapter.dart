import 'package:flutter/foundation.dart';

import '../document_view/quark_document.dart';

/// What a caller knows about one chapter of a book: still loading, its
/// blocks, or why it could not be read.
///
/// `QuarkBookView` asks for one per chapter through its chapter builder and
/// draws each case. A chapter the caller has released goes back to
/// [BookChapterLoading].
@immutable
sealed class BookChapter {
  const BookChapter();
}

/// A chapter whose blocks have not arrived, or were released.
@immutable
class BookChapterLoading extends BookChapter {
  /// Creates a loading chapter.
  const BookChapterLoading();
}

/// A chapter whose blocks are ready to draw.
@immutable
class BookChapterLoaded extends BookChapter {
  /// Creates a loaded chapter from its [blocks].
  const BookChapterLoaded(this.blocks);

  /// The chapter's blocks in reading order, as `QuarkDocument.parse` returns
  /// them for one chapter stream.
  final List<QuarkDocumentBlock> blocks;
}

/// A chapter that could not be loaded.
@immutable
class BookChapterFailed extends BookChapter {
  /// Creates a failed chapter with the caller's [error] sentence.
  const BookChapterFailed(this.error);

  /// The user-facing sentence the caller composed.
  final String error;
}
