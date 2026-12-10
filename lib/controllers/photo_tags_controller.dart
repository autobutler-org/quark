import 'package:flutter/foundation.dart';
import 'package:quark/models/photo_tag.dart';
import 'package:quark/services/demo_photos_service.dart';
import 'package:quark/services/photo_tags_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef ListPhotoTagsFn = Future<List<PhotoTag>> Function();
typedef ApplyPhotoTagsFn =
    Future<PhotoTagsApplied> Function(
      List<PhotoTagTarget> photos, {
      List<String> add,
      List<int> remove,
    });
typedef RenamePhotoTagFn = Future<PhotoTag> Function(int id, String name);
typedef DeletePhotoTagFn = Future<void> Function(int id);
typedef ListTagsOnPhotoFn =
    Future<List<PhotoTagOnPhoto>> Function(PhotoTagTarget photo);

/// State behind photo tags (#3567): the signed-in account's tag list with
/// counts, the tags on the photo being tagged, and the apply, rename and
/// remove calls.
///
/// Each account has its own tags. Another account's tag on a photo is listed
/// read-only with its owner's name; only the account's own tags are
/// suggested, renamed, removed or applied.
///
/// Service calls arrive as function parameters defaulting to
/// [PhotoTagsService], so a test passes fakes without a mocking library.
/// Every change lists the tags again, since counts move and an apply can
/// create tags. Failures come back raw; the page turns them into a sentence
/// with `Errors.photoTag`.
class PhotoTagsController extends ChangeNotifier with SafeNotifier {
  PhotoTagsController({
    ListPhotoTagsFn listTags = PhotoTagsService.listTags,
    ApplyPhotoTagsFn applyTags = PhotoTagsService.applyTags,
    RenamePhotoTagFn renameTag = PhotoTagsService.renameTag,
    DeletePhotoTagFn deleteTag = PhotoTagsService.deleteTag,
    ListTagsOnPhotoFn listTagsOnPhoto = PhotoTagsService.listTagsOnPhoto,
  }) : _listTags = listTags,
       _applyTags = applyTags,
       _renameTag = renameTag,
       _deleteTag = deleteTag,
       _listTagsOnPhoto = listTagsOnPhoto;

  /// A controller over Demo mode's sample tags, kept on the device for this
  /// run of the app (#1746).
  factory PhotoTagsController.demo() => PhotoTagsController(
    listTags: DemoPhotosService.listTags,
    applyTags: DemoPhotosService.applyTags,
    renameTag: DemoPhotosService.renameTag,
    deleteTag: DemoPhotosService.deleteTag,
    listTagsOnPhoto: DemoPhotosService.listTagsOnPhoto,
  );

  final ListPhotoTagsFn _listTags;
  final ApplyPhotoTagsFn _applyTags;
  final RenamePhotoTagFn _renameTag;
  final DeletePhotoTagFn _deleteTag;
  final ListTagsOnPhotoFn _listTagsOnPhoto;

  List<PhotoTag> _tags = const [];
  bool _hasLoaded = false;
  Object? _error;
  bool _isApplying = false;
  final Set<int> _busyTags = {};

  PhotoTagTarget? _photo;
  List<PhotoTagOnPhoto> _photoTags = const [];
  Object? _photoError;

  /// Bumped by every load of the tag list, so a slow response cannot
  /// overwrite a newer one.
  int _generation = 0;

  /// Bumped by every load of [photoTags], for the same reason.
  int _photoGeneration = 0;

  /// The account's tags, in the Quark's order.
  List<PhotoTag> get tags => _tags;

  /// The account's tags as the package shows them: the tag list, and the
  /// editor's suggestions.
  List<PhotoTagItem> get tagItems => [
    for (final tag in _tags)
      PhotoTagItem(id: '${tag.id}', name: tag.name, count: tag.count),
  ];

  /// Whether any load of the tag list has succeeded, so a refresh keeps the
  /// rows showing.
  bool get hasLoaded => _hasLoaded;

  /// Why the last load of the tag list failed, or null. Raw; the page
  /// composes the copy with `'load your tags'`.
  Object? get error => _error;

  /// Whether an [apply] is in flight.
  bool get isApplying => _isApplying;

  /// Ids of tags with a rename or a remove in flight.
  Set<int> get busyTagIds => Set.unmodifiable(_busyTags);

  /// The photo [loadPhoto] last asked about, or null.
  PhotoTagTarget? get photo => _photo;

  /// Every account's tags on [photo].
  List<PhotoTagOnPhoto> get photoTags => _photoTags;

  /// The tags on [photo] as the package shows them: another account's tag
  /// carries its owner's name, the account's own carries none.
  List<PhotoTagItem> get photoTagItems => [
    for (final tag in _photoTags)
      PhotoTagItem(
        id: '${tag.id}',
        name: tag.name,
        ownerName: tag.mine ? null : tag.owner,
      ),
  ];

  /// Why the last [loadPhoto] failed, or null. Raw.
  Object? get photoError => _photoError;

  /// Fetches the account's tags. A newer load supersedes this one.
  Future<void> load() async {
    final generation = ++_generation;
    notifyListeners();
    try {
      final tags = await _listTags();
      if (!_isCurrent(generation)) return;
      _tags = tags;
      _error = null;
      _hasLoaded = true;
    } catch (error) {
      if (!_isCurrent(generation)) return;
      _error = error;
    } finally {
      if (_isCurrent(generation)) notifyListeners();
    }
  }

  /// Fetches every account's tags on [photo], for the editor opened on one
  /// photo. A load for another photo supersedes this one.
  Future<void> loadPhoto(PhotoTagTarget photo) async {
    final generation = ++_photoGeneration;
    if (photo != _photo) _photoTags = const [];
    _photo = photo;
    _photoError = null;
    notifyListeners();
    try {
      final tags = await _listTagsOnPhoto(photo);
      if (!_isCurrentPhoto(generation)) return;
      _photoTags = tags;
    } catch (error) {
      if (!_isCurrentPhoto(generation)) return;
      _photoError = error;
    } finally {
      if (_isCurrentPhoto(generation)) notifyListeners();
    }
  }

  /// Forgets the photo [loadPhoto] asked about, for an editor closed.
  void clearPhoto() {
    _photoGeneration++;
    _photo = null;
    _photoTags = const [];
    _photoError = null;
    notifyListeners();
  }

  /// Puts the tags named in [add] on every one of [photos] and takes the
  /// tags with the ids in [remove] off them. A name the account has no tag
  /// for creates one. Returns what the Quark did, or throws its refusal for
  /// the page to word with `'tag the photos'`. A second apply while one is
  /// in flight is ignored and returns null.
  Future<PhotoTagsApplied?> apply(
    List<PhotoTagTarget> photos, {
    List<String> add = const [],
    List<int> remove = const [],
  }) async {
    if (_isApplying) return null;
    _isApplying = true;
    notifyListeners();
    try {
      final applied = await _applyTags(photos, add: add, remove: remove);
      await _reload();
      return applied;
    } finally {
      _isApplying = false;
      notifyListeners();
    }
  }

  /// Renames the account's tag [id] to [name]. Null on success, otherwise
  /// the failure, for the page to word with `'rename the tag'`.
  Future<Object?> rename(int id, String name) =>
      _act(id, () => _renameTag(id, name));

  /// Deletes the account's tag [id], taking it off every photo. Null on
  /// success, otherwise the failure, for the page to word with
  /// `'remove the tag'`.
  Future<Object?> remove(int id) => _act(id, () => _deleteTag(id));

  /// Runs [request] with [id] marked busy, one change per tag at a time, and
  /// reloads when it worked.
  Future<Object?> _act(int id, Future<void> Function() request) async {
    if (_busyTags.contains(id)) return null;
    _busyTags.add(id);
    notifyListeners();
    try {
      await request();
      await _reload();
      return null;
    } catch (error) {
      return error;
    } finally {
      _busyTags.remove(id);
      notifyListeners();
    }
  }

  /// Lists the tags again, and the tags on [photo] when one is open.
  Future<void> _reload() async {
    final photo = _photo;
    await Future.wait([load(), if (photo != null) loadPhoto(photo)]);
  }

  bool _isCurrent(int generation) => !isDisposed && generation == _generation;

  bool _isCurrentPhoto(int generation) =>
      !isDisposed && generation == _photoGeneration;
}
