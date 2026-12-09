import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';

/// The words that state what archiving a photo and making it private do
/// (#3499, #4487), shown where either is done and at the top of the view
/// that lists them, so a person never has to guess whether a photo was
/// deleted or whether someone else stopped seeing it.
abstract final class PhotoMarkCopy {
  /// What archiving does.
  static const String archiveRules =
      "Archived photos leave your library and search. They stay in albums "
      "they're already in — remove them there if you want them gone from an "
      "album. Nothing is deleted, and other people's views don't change.";

  /// What making a photo private does.
  static const String privateRules =
      'Private photos leave your library, search, albums and slideshows until '
      "you enter your password. Nothing is deleted, and other people's views "
      "don't change.";

  /// The rules for [mark].
  static String rulesFor(PhotoMark mark) => switch (mark) {
    PhotoMark.archived => archiveRules,
    PhotoMark.private => privateRules,
  };

  /// What the action that adds [mark] is called.
  static String addLabel(PhotoMark mark) => switch (mark) {
    PhotoMark.archived => 'Archive',
    PhotoMark.private => 'Move to private',
  };

  /// What the action that takes [mark] off is called.
  static String removeLabel(PhotoMark mark) => switch (mark) {
    PhotoMark.archived => 'Unarchive',
    PhotoMark.private => 'Remove from private',
  };

  /// [mark] added to [photos], worded for a sentence: "archive the photo",
  /// "move 3 photos to private".
  static String addAction(PhotoMark mark, String photos) => switch (mark) {
    PhotoMark.archived => 'archive $photos',
    PhotoMark.private => 'move $photos to private',
  };

  /// [mark] taken off [photos], worded for a sentence.
  static String removeAction(PhotoMark mark, String photos) => switch (mark) {
    PhotoMark.archived => 'unarchive $photos',
    PhotoMark.private => 'take $photos out of private',
  };

  /// What a finished mark says, for [count] photos.
  static String done(PhotoMark mark, {required bool marked, int count = 1}) {
    final photos = count == 1 ? '1 photo' : '$count photos';
    return switch ((mark, marked)) {
      (PhotoMark.archived, true) => 'Archived $photos',
      (PhotoMark.archived, false) => 'Unarchived $photos',
      (PhotoMark.private, true) => 'Moved $photos to private',
      (PhotoMark.private, false) => 'Took $photos out of private',
    };
  }
}

/// Asks before [count] photos get [mark], with the rules as the message, so
/// the rules are read where the action is taken. True to go ahead.
Future<bool> confirmPhotoMark(
  BuildContext context,
  PhotoMark mark, {
  required int count,
}) async {
  final photos = count == 1 ? '1 photo' : '$count photos';
  final title = switch (mark) {
    PhotoMark.archived => 'Archive $photos?',
    PhotoMark.private => 'Move $photos to private?',
  };
  final confirmed = await confirmAction(
    context,
    title: title,
    message: PhotoMarkCopy.rulesFor(mark),
    confirmLabel: PhotoMarkCopy.addLabel(mark),
    keyPrefix: 'photo_mark_${mark.apiValue}',
  );
  return confirmed == true;
}
