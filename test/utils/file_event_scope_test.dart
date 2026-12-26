import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/file_event_scope.dart';

/// #2763: the Files page refreshed on every listing event anywhere on the
/// Quark. These pin which events reach the folder on screen.
void main() {
  FileEvent event(String kind, String path, {String? newPath}) =>
      FileEvent(kind: kind, path: path, newPath: newPath);

  const open = '/groups/family';

  test('matches events that affect the open folder and ignores the rest', () {
    final cases = <(String, FileEvent, String, bool)>[
      // Inside the open folder
      (
        'upload direct child',
        event('upload', 'groups/family/a.txt'),
        open,
        true,
      ),
      (
        'delete direct child',
        event('delete', 'groups/family/a.txt'),
        open,
        true,
      ),
      ('move direct child', event('move', 'groups/family/a.txt'), open, true),
      (
        'new_folder direct child',
        event('new_folder', 'groups/family/a.txt'),
        open,
        true,
      ),
      ('upload naming folder', event('upload', 'groups/family'), open, true),
      (
        'deeper child upload',
        event('upload', 'groups/family/trip/day1'),
        open,
        true,
      ),
      (
        'access changed on child',
        event('access_changed', 'groups/family/a'),
        open,
        true,
      ),
      (
        'moved in from elsewhere',
        event('move', 'users/ada/a.txt', newPath: 'groups/family/a.txt'),
        open,
        true,
      ),
      (
        'moved out to elsewhere',
        event('move', 'groups/family/a.txt', newPath: 'users/ada/a.txt'),
        open,
        true,
      ),
      // Open folder or above it
      ('folder deleted', event('delete', 'groups/family'), open, true),
      (
        'folder moved',
        event('move', 'groups/family', newPath: 'groups/kin'),
        open,
        true,
      ),
      ('ancestor deleted', event('delete', 'groups'), open, true),
      (
        'ancestor access changed',
        event('access_changed', 'groups'),
        open,
        true,
      ),
      // Elsewhere
      ('sibling upload', event('upload', 'groups/everyone'), open, false),
      (
        'same-prefix folder',
        event('upload', 'groups/family-old/a'),
        open,
        false,
      ),
      (
        'move between other folders',
        event('move', 'users/ada/a', newPath: 'users/bob/a'),
        open,
        false,
      ),
      ('delete in other home', event('delete', 'users/bob/a.txt'), open, false),
      // Cannot be placed
      ('resync', event('resync', ''), open, true),
      ('access_changed no path', event('access_changed', ''), open, true),
      ('upload no path', event('upload', ''), open, true),
      // Non-listing events
      ('job_progress', event('job_progress', 'groups/family/a'), open, false),
      ('trash_changed', event('trash_changed', 'groups/family/a'), open, false),
      (
        'chat_message_created',
        event('chat_message_created', 'groups/family/a'),
        open,
        false,
      ),
      (
        'calendar_changed',
        event('calendar_changed', 'groups/family/a'),
        open,
        false,
      ),
      (
        'account_changed',
        event('account_changed', 'groups/family/a'),
        open,
        false,
      ),
      ('something_new', event('something_new', 'groups/family/a'), open, false),
      // Path spellings
      (
        'leading and trailing slashes',
        event('delete', '/groups/family/a/'),
        'groups/family/',
        true,
      ),
      ('empty root sees every change', event('upload', 'users/bob'), '', true),
      ('slash root sees every change', event('upload', 'users/bob'), '/', true),
    ];

    for (final (label, ev, folder, expected) in cases) {
      expect(eventAffectsFolder(ev, folder), expected, reason: label);
    }
  });
}
