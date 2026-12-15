import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/music_command.dart';

void main() {
  test('reads a frame\'s play/pause and next, and nothing else', () {
    final toggle = MusicCommand.fromEvent('music_command', {
      'action': 'toggle',
      'serial': 'USB1',
      'relPath': 'Music/one.mp3',
    })!;
    expect(toggle.action, MusicCommandAction.toggle);
    expect(toggle.serial, 'USB1');
    expect(toggle.relPath, 'Music/one.mp3');
    expect(
      MusicCommand.fromEvent('music_command', {
        'action': 'next',
        'relPath': 'a.mp3',
      })?.action,
      MusicCommandAction.next,
    );

    for (final (kind, data) in <(String, Object?)>[
      ('upload', {'action': 'next', 'relPath': 'a.mp3'}),
      ('music_command', {'action': 'stop', 'relPath': 'a.mp3'}),
      ('music_command', {'action': 'next', 'relPath': ''}),
      ('music_command', null),
      ('music_command', 'next'),
    ]) {
      expect(MusicCommand.fromEvent(kind, data), isNull, reason: '$kind $data');
    }
  });

  test('is for one track on one drive', () {
    const command = MusicCommand(
      action: MusicCommandAction.next,
      serial: '',
      relPath: 'Music/one.mp3',
    );
    expect(command.isFor(serial: '', relPath: 'Music/one.mp3'), isTrue);
    expect(command.isFor(serial: '', relPath: '/Music/one.mp3'), isTrue);
    expect(command.isFor(serial: 'USB1', relPath: 'Music/one.mp3'), isFalse);
    expect(command.isFor(serial: '', relPath: 'Music/two.mp3'), isFalse);
  });
}
