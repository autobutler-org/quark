import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/windows_paths.dart';

/// How folder backup writes a Windows path (#5684).
void main() {
  test('a path from Windows gets slashes and loses its prefix', () {
    expect(fromWindowsPath(r'C:\Users\ada\Docs\'), 'C:/Users/ada/Docs');
    expect(fromWindowsPath(r'\\?\C:\Users\ada'), 'C:/Users/ada');
    expect(fromWindowsPath(r'\\?\UNC\nas\share\a'), '//nas/share/a');
    expect(fromWindowsPath(r'\\nas\share'), '//nas/share');
    expect(fromWindowsPath(r'D:\'), 'D:');
  });

  test('Windows gets the long form', () {
    expect(toWindowsPath('C:/Users/ada'), r'\\?\C:\Users\ada');
    expect(toWindowsPath('D:'), r'\\?\D:\');
    expect(toWindowsPath('//nas/share/a'), r'\\?\UNC\nas\share\a');
  });

  test('the person sees the path they know', () {
    expect(shownPath('C:/Users/ada'), r'C:\Users\ada');
    expect(shownPath('/home/ada/a'), '/home/ada/a');
  });
}
