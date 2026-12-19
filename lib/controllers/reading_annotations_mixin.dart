import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/book_reader_controller.dart'
    show
        DeleteAnnotationFn,
        ListAnnotationsFn,
        SaveAnnotationFn,
        UploadBookNotesFn;
import 'package:quark/models/reading_annotation.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A reader's bookmarks, highlights and notes in one book (#4870, #4871,
/// #4906), shared by the EPUB and PDF readers so both save, retry, remove,
/// list and export marks the same way through `/api/v0/reading/annotations`.
///
/// Every change is optimistic: the mark shows at once, saves in the
/// background with [annotationRetryAttempts] retries [annotationRetryDelay]
/// apart, and is put back as it was, with [annotationError] set, if the Quark
/// still refuses. A mark changed again before its save lands keeps the newer
/// change. A reader opening another book bumps [annotationGeneration], which
/// drops answers for the book it left.
///
/// The reader supplies the services, how marks sort ([compareAnnotations]),
/// and hooks run as a mark lands ([onAnnotationStored]) or leaves
/// ([onAnnotationRemoved]), such as re-anchoring an EPUB highlight.
mixin ReadingAnnotationsMixin on ChangeNotifier {
  /// The book's files-relative path.
  String get path;

  /// The drive the book is on; null for the internal drive.
  String? get serial;

  /// Lists the book's marks.
  ListAnnotationsFn get listAnnotations;

  /// Creates or replaces a mark.
  SaveAnnotationFn get saveAnnotation;

  /// Deletes a mark.
  DeleteAnnotationFn get deleteAnnotation;

  /// Writes the exported notebook into Files.
  UploadBookNotesFn get uploadBytes;

  /// How long to wait before retrying a failed save or delete.
  Duration get annotationRetryDelay;

  /// How many automatic retries follow a failed save or delete.
  int get annotationRetryAttempts;

  /// The clock stamping a mark's change.
  DateTime Function() get clock;

  /// Which book is open; a change drops answers for the one before.
  @protected
  int get annotationGeneration;

  /// Reading order of two marks.
  @protected
  int compareAnnotations(ReadingAnnotation a, ReadingAnnotation b);

  /// Runs once [annotation] is in [annotations], new or changed.
  @protected
  void onAnnotationStored(ReadingAnnotation annotation) {}

  /// Runs once the mark [id] has left [annotations].
  @protected
  void onAnnotationRemoved(String id) {}

  /// Runs after [annotations] is replaced wholesale.
  @protected
  void onAnnotationsReplaced() {}

  /// The notebook as Markdown, for Copy all and Save to Files (#4871).
  String get notebookMarkdown;

  /// The file name the notebook saves under (#4871).
  String get notebookFileName;

  List<ReadingAnnotation> _annotations = const [];
  final _annotationMutations = <String, int>{};
  int _mutationSeq = 0;
  String? _annotationError;
  bool _annotationsLoading = false;
  Object? _annotationsLoadError;
  BookNotebookFilter _notebookFilter = BookNotebookFilter.all;
  bool _isExportingNotes = false;

  /// Every bookmark and highlight stored for this book, in reading order.
  List<ReadingAnnotation> get annotations => _annotations;

  /// Whether annotations are currently loading.
  bool get annotationsLoading => _annotationsLoading;

  /// Error from loading this book's annotations, or null when loaded cleanly.
  Object? get annotationsLoadError => _annotationsLoadError;

  /// Latest user-facing error from an annotation save or delete that failed
  /// even after automatic retries, or null when none is pending.
  String? get annotationError => _annotationError;

  /// Clears [annotationError] once the page has surfaced it.
  void clearAnnotationError() {
    if (_annotationError == null) return;
    _annotationError = null;
  }

  /// Active filter chip in the notebook panel (#4871).
  BookNotebookFilter get notebookFilter => _notebookFilter;

  /// Sets the active filter chip in the notebook panel (#4871).
  void setNotebookFilter(BookNotebookFilter filter) {
    if (_notebookFilter == filter) return;
    _notebookFilter = filter;
    notifyListeners();
  }

  /// Whether exporting the notebook to a file in Files is currently running.
  bool get isExportingNotes => _isExportingNotes;

  /// Forgets the last book's marks while the next book's load.
  @protected
  void resetAnnotations() {
    _annotations = const [];
    _annotationMutations.clear();
    _annotationError = null;
    _annotationsLoading = true;
    _annotationsLoadError = null;
  }

  /// Takes the marks [loaded] for the open book, or [error] when they could
  /// not be read.
  @protected
  void setLoadedAnnotations(List<ReadingAnnotation> loaded, Object? error) {
    _annotations = List.of(loaded)..sort(compareAnnotations);
    _annotationsLoadError = error;
    _annotationsLoading = false;
    onAnnotationsReplaced();
  }

  /// Reloads this book's annotations, clearing any prior notebook load error
  /// (#4871).
  Future<void> reloadAnnotations() async {
    final generation = annotationGeneration;
    _annotationsLoading = true;
    _annotationsLoadError = null;
    notifyListeners();
    try {
      final loaded = await listAnnotations(path, serial: serial);
      if (generation != annotationGeneration) return;
      setLoadedAnnotations(loaded, null);
    } catch (e) {
      if (generation != annotationGeneration) return;
      _annotationsLoadError = e;
      _annotationsLoading = false;
    }
    notifyListeners();
  }

  /// The stored mark [id], or null.
  ReadingAnnotation? findAnnotation(String id) {
    for (final item in _annotations) {
      if (item.id == id) return item;
    }
    return null;
  }

  /// Saves the color of highlight [id] as [color] (#4870).
  @protected
  Future<void> saveHighlightColor(String id, BookHighlightColor color) async {
    final existing = findAnnotation(id);
    if (existing == null || existing.color == color) return;
    await saveAnnotationOptimistic(
      existing.copyWith(color: color, updatedAt: clock().toUtc()),
      previous: existing,
      failureAction: 'save your highlight',
    );
  }

  /// Sets or clears the note on bookmark or highlight [id] (#4870, #4871).
  Future<void> updateAnnotationNote(String id, String note) async {
    final existing = findAnnotation(id);
    if (existing == null) return;
    final trimmed = clampAnnotationRunes(
      note.trim(),
      ReadingAnnotation.maxNoteChars,
    );
    if (existing.note == trimmed) return;
    await saveAnnotationOptimistic(
      existing.copyWith(note: trimmed, updatedAt: clock().toUtc()),
      previous: existing,
      failureAction: 'save your note',
    );
  }

  /// Writes the notebook's Markdown into [folder] in Files through
  /// [uploadBytes], returning the final saved file name (#4871).
  Future<String> exportNotesToFolder(String folder) async {
    _isExportingNotes = true;
    notifyListeners();
    try {
      final fileName = notebookFileName;
      final landed = await uploadBytes(
        toRootDir(folder),
        fileName,
        utf8.encode(notebookMarkdown),
        keepBoth: true,
      );
      return (landed.isEmpty ? fileName : landed.first).split('/').last;
    } finally {
      _isExportingNotes = false;
      notifyListeners();
    }
  }

  /// Removes bookmark or highlight [id] optimistically, retrying automatically
  /// on failure (#4870).
  Future<void> removeAnnotation(String id) async {
    final existing = findAnnotation(id);
    if (existing == null) return;
    final generation = annotationGeneration;
    final version = ++_mutationSeq;
    _annotationMutations[id] = version;
    _dropLocal(id);
    notifyListeners();

    final action = existing.kind == ReadingAnnotationKind.bookmark
        ? 'remove your bookmark'
        : 'remove your highlight';
    try {
      await _withRetry(
        () async {
          try {
            await deleteAnnotation(id);
          } on ApiException catch (e) {
            // Already deleted on another device: treat as gone.
            if (e.statusCode != 404) rethrow;
          }
        },
        generation: generation,
        annotationId: id,
        version: version,
      );
    } catch (e) {
      if (generation != annotationGeneration ||
          _annotationMutations[id] != version) {
        return;
      }
      _upsertLocal(existing);
      _annotationError = Errors.message(e, action);
      notifyListeners();
    }
  }

  /// Shows [next] at once and saves it, putting back [previous] (or dropping
  /// a new mark) with [failureAction] in [annotationError] if every retry
  /// fails. Returns whether it saved.
  @protected
  Future<bool> saveAnnotationOptimistic(
    ReadingAnnotation next, {
    required ReadingAnnotation? previous,
    required String failureAction,
  }) async {
    final generation = annotationGeneration;
    final version = ++_mutationSeq;
    _annotationMutations[next.id] = version;
    _upsertLocal(next);
    notifyListeners();

    bool stale() =>
        generation != annotationGeneration ||
        _annotationMutations[next.id] != version;
    try {
      final stored = await _withRetry(
        () => saveAnnotation(next),
        generation: generation,
        annotationId: next.id,
        version: version,
      );
      if (stale()) return true;
      _upsertLocal(stored);
      notifyListeners();
      return true;
    } catch (e) {
      if (stale()) return false;
      if (previous != null) {
        _upsertLocal(previous);
      } else {
        _dropLocal(next.id);
      }
      _annotationError = Errors.message(e, failureAction);
      notifyListeners();
      return false;
    }
  }

  Future<T> _withRetry<T>(
    Future<T> Function() action, {
    required int generation,
    required String annotationId,
    required int version,
  }) async {
    bool current() =>
        generation == annotationGeneration &&
        _annotationMutations[annotationId] == version;
    final totalAttempts = math.max(1, annotationRetryAttempts + 1);
    Object? lastError;
    StackTrace? lastStack;
    for (var attempt = 0; attempt < totalAttempts; attempt++) {
      try {
        return await action();
      } catch (e, stack) {
        lastError = e;
        lastStack = stack;
        if (attempt + 1 >= totalAttempts || !current()) break;
        if (annotationRetryDelay > Duration.zero) {
          await Future<void>.delayed(annotationRetryDelay);
        }
        if (!current()) break;
      }
    }
    Error.throwWithStackTrace(lastError!, lastStack!);
  }

  void _upsertLocal(ReadingAnnotation annotation) {
    _annotations = [
      for (final item in _annotations)
        if (item.id != annotation.id) item,
      annotation,
    ]..sort(compareAnnotations);
    onAnnotationStored(annotation);
  }

  void _dropLocal(String id) {
    _annotations = [
      for (final item in _annotations)
        if (item.id != id) item,
    ];
    onAnnotationRemoved(id);
  }
}
