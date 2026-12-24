/// Limits on the document drafts kept on this device (#5390).
abstract final class DocumentDraftConfig {
  /// The folder drafts live in, under the app's private support directory.
  /// `android/app/src/main/res/xml` names it too, to keep it out of backups.
  static const String directoryName = 'document_drafts';

  /// How long after an edit the draft is written. Typing on does not push it
  /// back, so a crash costs no more than this.
  static const Duration writeDelay = Duration(seconds: 1);

  /// The largest document kept as a draft (10 MiB). A bigger one is not kept.
  static const int maxDraftBytes = 10 << 20;

  /// The most all drafts on this device take together (50 MiB). Past it the
  /// oldest go first.
  static const int maxTotalBytes = 50 << 20;

  /// How long a draft is kept after it was last written.
  static const Duration maxAge = Duration(days: 30);
}
