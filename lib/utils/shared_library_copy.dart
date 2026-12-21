/// The words for moving photos into the household's shared library and back
/// out (#4181), shared by the selection bar, a photo's menu and the viewer.
abstract final class SharedLibraryCopy {
  /// What the action is called: adding when [add], else removing.
  static String label({required bool add}) =>
      add ? 'Add to shared library' : 'Remove from shared library';

  /// The action on [photos], worded for a sentence: "add 3 photos to the
  /// shared library".
  static String action(String photos, {required bool add}) => add
      ? 'add $photos to the shared library'
      : 'remove $photos from the shared library';

  /// What a finished move says, for [count] photos.
  static String done({required bool add, int count = 1}) {
    final photos = count == 1 ? '1 photo' : '$count photos';
    return add
        ? 'Added $photos to the shared library'
        : 'Moved $photos back to your own photos';
  }
}
