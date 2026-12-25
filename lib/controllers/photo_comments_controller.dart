import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/photo_comments.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/photo_comments_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// State behind the comments sheet for one photo in a shared album (#4182):
/// loads the photo's comments and reactions, sends, edits and deletes
/// comments, sets this account's reaction, and marks the comments seen.
///
/// Reloads on a `photo_comments_changed` event naming this photo, and on
/// `resync`, so two people looking at the same photo see each other's words
/// arrive. Service calls default to [PhotoCommentsService]; tests pass fakes
/// without mocking.
class PhotoCommentsController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller for the album item [itemId] of [albumId].
  PhotoCommentsController({
    required this.albumId,
    required this.itemId,
    Future<PhotoCommentThread> Function(int albumId, int itemId) loadThread =
        PhotoCommentsService.thread,
    Future<PhotoCommentThread> Function(int albumId, int itemId, String text)
        addComment =
        PhotoCommentsService.add,
    Future<PhotoCommentThread> Function(
          int albumId,
          int itemId,
          int commentId,
          String text,
        )
        editComment =
        PhotoCommentsService.edit,
    Future<PhotoCommentThread> Function(int albumId, int itemId, int commentId)
        deleteComment =
        PhotoCommentsService.delete,
    Future<PhotoCommentThread> Function(
          int albumId,
          int itemId,
          String? reaction,
        )
        setReaction =
        PhotoCommentsService.react,
    Future<void> Function(int albumId, int itemId) markSeen =
        PhotoCommentsService.markSeen,
    Stream<FileEvent>? events,
  }) : _loadThread = loadThread,
       _addComment = addComment,
       _editComment = editComment,
       _deleteComment = deleteComment,
       _setReaction = setReaction,
       _markSeen = markSeen {
    _eventSub = (events ?? EventsService.instance.events).listen(_onEvent);
  }

  /// The album the photo is in.
  final int albumId;

  /// The photo's album item.
  final int itemId;

  final Future<PhotoCommentThread> Function(int albumId, int itemId)
  _loadThread;
  final Future<PhotoCommentThread> Function(
    int albumId,
    int itemId,
    String text,
  )
  _addComment;
  final Future<PhotoCommentThread> Function(
    int albumId,
    int itemId,
    int commentId,
    String text,
  )
  _editComment;
  final Future<PhotoCommentThread> Function(
    int albumId,
    int itemId,
    int commentId,
  )
  _deleteComment;
  final Future<PhotoCommentThread> Function(
    int albumId,
    int itemId,
    String? reaction,
  )
  _setReaction;
  final Future<void> Function(int albumId, int itemId) _markSeen;
  StreamSubscription<FileEvent>? _eventSub;

  PhotoCommentThread? _thread;
  Object? _error;
  int _generation = 0;
  final Set<int> _busyCommentIds = {};

  /// Whether the comments have loaded at least once.
  bool get hasLoaded => _thread != null;

  /// Raw error from the last load, or null.
  Object? get error => _error;

  /// The comments, oldest first, as the Quark sent them.
  List<PhotoComment> get comments => _thread?.comments ?? const [];

  /// Everyone's reactions to the photo.
  List<PhotoReactionEntry> get reactions => _thread?.reactions ?? const [];

  /// This account's own reaction, or null for none.
  PhotoReactionKind? get myReaction => _thread?.myReaction;

  /// Whether a new comment or an edit is being saved.
  bool get isSending => _isSending;
  bool _isSending = false;

  /// Whether a reaction is being saved.
  bool get isReacting => _isReacting;
  bool _isReacting = false;

  /// How many comments and edits have been saved, which tells the panel when
  /// to clear its text box.
  int get sentCount => _sentCount;
  int _sentCount = 0;

  /// IDs of comments with an edit or delete in flight.
  Set<int> get busyCommentIds => Set.unmodifiable(_busyCommentIds);

  /// Whether anything was sent, edited, deleted or reacted to, so the page
  /// can refresh its counts.
  bool get changed => _changed;
  bool _changed = false;

  void _onEvent(FileEvent event) {
    if (!hasLoaded) return;
    final data = event.data;
    final mine =
        event.kind == 'photo_comments_changed' &&
        data is Map &&
        data['albumId'] == albumId &&
        data['itemId'] == itemId;
    if (mine || event.kind == 'resync') unawaited(load());
  }

  /// Loads the photo's comments and reactions, and marks them seen. What is
  /// showing stays while a reload runs.
  Future<void> load() async {
    final generation = ++_generation;
    try {
      final thread = await _loadThread(albumId, itemId);
      if (!_isCurrent(generation)) return;
      _show(thread);
      _error = null;
    } catch (error) {
      if (!_isCurrent(generation)) return;
      _error = error;
    }
    notifyListeners();
  }

  /// Sends a new comment. Returns null on success or the raw error.
  Future<Object?> send(String text) =>
      _save(() => _addComment(albumId, itemId, text));

  /// Replaces the text of this account's comment [commentId]. Returns null on
  /// success or the raw error.
  Future<Object?> edit(int commentId, String text) => _onComment(
    commentId,
    () => _save(() => _editComment(albumId, itemId, commentId, text)),
  );

  /// Deletes the comment [commentId]. Returns null on success or the raw
  /// error.
  Future<Object?> delete(int commentId) => _onComment(
    commentId,
    () => _apply(() => _deleteComment(albumId, itemId, commentId)),
  );

  /// Sets this account's reaction to [kind], or takes it off for null.
  /// Returns null on success or the raw error.
  Future<Object?> react(PhotoReactionKind? kind) async {
    if (_isReacting) return null;
    _isReacting = true;
    notifyListeners();
    final error = await _apply(
      () => _setReaction(albumId, itemId, kind?.apiValue),
    );
    _isReacting = false;
    notifyListeners();
    return error;
  }

  Future<Object?> _save(Future<PhotoCommentThread> Function() request) async {
    if (_isSending) return null;
    _isSending = true;
    notifyListeners();
    final error = await _apply(request);
    _isSending = false;
    if (error == null) _sentCount++;
    notifyListeners();
    return error;
  }

  Future<Object?> _onComment(
    int commentId,
    Future<Object?> Function() change,
  ) async {
    if (!_busyCommentIds.add(commentId)) return null;
    notifyListeners();
    final error = await change();
    _busyCommentIds.remove(commentId);
    notifyListeners();
    return error;
  }

  /// Runs [request] and shows the thread it answers.
  Future<Object?> _apply(Future<PhotoCommentThread> Function() request) async {
    try {
      final thread = await request();
      if (isDisposed) return null;
      _generation++;
      _changed = true;
      _show(thread);
      _error = null;
      return null;
    } catch (error) {
      return error;
    }
  }

  /// Shows [thread] and tells the Quark this account has seen it. A failed
  /// mark only leaves the photo counted as new until the next look.
  void _show(PhotoCommentThread thread) {
    _thread = thread;
    unawaited(_markSeen(albumId, itemId).catchError((Object _) {}));
  }

  bool _isCurrent(int generation) => !isDisposed && generation == _generation;

  @override
  void dispose() {
    _eventSub?.cancel();
    super.dispose();
  }
}
