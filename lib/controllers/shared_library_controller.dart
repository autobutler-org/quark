import 'package:flutter/foundation.dart';
import 'package:quark/models/group.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/services/groups_service.dart';
import 'package:quark/services/shared_library_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Holds the admin's Settings section for the household's shared photo
/// library (#4181): whether it is on, who is in it, and the save of each
/// change.
///
/// Every change is saved at once, and the Quark's answer replaces what is
/// shown. A failed save leaves what was there and sets [error].
class SharedLibraryController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller. A test passes fakes for the service calls.
  SharedLibraryController({
    Future<SharedLibrary> Function() get = SharedLibraryService.get,
    Future<SharedLibrary> Function({required bool enabled, int? groupId}) set =
        SharedLibraryService.set,
    Future<List<Group>> Function() listGroups = GroupsService.list,
  }) : _get = get,
       _set = set,
       _listGroups = listGroups;

  final Future<SharedLibrary> Function() _get;
  final Future<SharedLibrary> Function({required bool enabled, int? groupId})
  _set;
  final Future<List<Group>> Function() _listGroups;

  SharedLibrary _library = const SharedLibrary.off();
  List<Group> _groups = const [];
  bool _isLoading = true;
  bool _hasLoaded = false;
  bool _isSaving = false;
  String? _error;

  /// The library as last loaded or saved.
  SharedLibrary get library => _library;

  /// The groups it can be shared with, everyone's first. Empty until [load]
  /// lists them, or when listing them failed.
  List<Group> get groups => _groups;

  /// Whether the setting is still being read.
  bool get isLoading => _isLoading;

  /// Whether the setting can be changed: it has been read, and no change is
  /// being saved.
  bool get canChange => _hasLoaded && !_isSaving;

  /// The last load or save that failed, worded for the user, or null.
  String? get error => _error;

  /// Reads the setting and the groups.
  Future<void> load() async {
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      _library = await _get();
      _hasLoaded = true;
      _groups = await _listGroups();
    } catch (e) {
      _error = Errors.message(e, 'load the shared library setting');
    }
    _isLoading = false;
    notifyListeners();
  }

  /// Turns the library on, for everyone on the Quark, or off, which leaves
  /// its photos where they are.
  Future<void> setEnabled(bool enabled) => _save(enabled: enabled);

  /// Shares the library with the members of the group [id].
  Future<void> chooseGroup(int id) async {
    if (id == _library.groupId) return;
    await _save(enabled: true, groupId: id);
  }

  Future<void> _save({required bool enabled, int? groupId}) async {
    _isSaving = true;
    _error = null;
    notifyListeners();
    try {
      _library = await _set(enabled: enabled, groupId: groupId);
    } catch (e) {
      _error = Errors.message(e, 'save the shared library setting');
    }
    _isSaving = false;
    notifyListeners();
  }
}
