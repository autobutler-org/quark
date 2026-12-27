// cspell:ignore crdownload pyvenv venv CACHEDIR gvfs gvfsd usrdata

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/computer_backup_rules.dart';

/// Which files and folders a computer's backup passes over (#5574).
void main() {
  test('unfinished and temporary files are passed over', () {
    for (final name in [
      'film.mkv.part',
      'setup.exe.crdownload',
      'Photo.DOWNLOAD',
      r'~$letter.docx',
      'notes.txt~',
      'x.tmp',
      '.letter.swp',
      'Thumbs.db',
      'desktop.ini',
    ]) {
      expect(isTemporaryName(name), isTrue, reason: name);
    }
    for (final name in ['part.pdf', 'a~b.txt', 'template.docx', 'tmp']) {
      expect(isTemporaryName(name), isFalse, reason: name);
    }
  });

  test('a target or venv folder is rebuildable only with its marker', () {
    bool has(String wanted, String file) => file == wanted;
    expect(isRebuildableFolder('node_modules', (_) => false), isTrue);
    expect(isRebuildableFolder('target', (_) => false), isFalse);
    expect(
      isRebuildableFolder('target', (f) => has('CACHEDIR.TAG', f)),
      isTrue,
    );
    expect(isRebuildableFolder('venv', (f) => has('pyvenv.cfg', f)), isTrue);
    expect(isRebuildableFolder('Holiday', (_) => true), isFalse);
  });

  test('system folders, and drives that are not', () {
    for (final path in [
      '/',
      '/usr/share',
      '/run/media',
      '/media/ada',
      '/mnt',
    ]) {
      expect(isSystemFolder(path), isTrue, reason: path);
    }
    for (final path in [
      '/run/media/ada/USB',
      '/media/ada/USB/Photos',
      '/mnt/data',
      '/data',
      '/usrdata',
    ]) {
      expect(isSystemFolder(path), isFalse, reason: path);
    }
  });

  test('system folders on Windows, on any drive', () {
    for (final path in [
      'C:/Windows/System32',
      'C:/program files/App',
      'C:/ProgramData',
      'D:/System Volume Information',
      'C:/Users',
    ]) {
      expect(isSystemFolder(path), isTrue, reason: path);
    }
    for (final path in ['D:', 'D:/Photos', 'C:/Users/ada/Documents']) {
      expect(isSystemFolder(path), isFalse, reason: path);
    }
  });

  test('finds network drives, with spaces in their path', () {
    expect(
      networkMounts(
        '/dev/sda1 / ext4 rw 0 0\n'
        'gvfsd-fuse /run/user/1000/gvfs fuse.gvfsd-fuse rw 0 0\n'
        r'https://quark.local/dav /home/ada/My\040Quark fuse rw 0 0'
        '\n'
        '/dev/sdb1 /media/ada/USB fuse rw 0 0\n',
      ),
      {'/run/user/1000/gvfs', '/home/ada/My Quark'},
    );
  });

  test('folder names are ones a drive can hold', () {
    expect(cleanFolderName('Taxes: 2025?'), 'Taxes_ 2025_');
    expect(cleanFolderName('Work. '), 'Work');
    expect(cleanFolderName('...'), 'folder');
    expect(uniqueFolderName('Docs', ['docs', 'Docs_(1)']), 'Docs_(2)');
  });
}
