/// Bounds and export settings for the app log kept on the client's own disk
/// (#1822, #4927).
abstract final class AppLogConfig {
  /// The folder under the app's support directory that holds the log.
  static const String directoryName = 'logs';

  /// The folder under the OS temp directory that holds the scrubbed export
  /// handed to the system share menu.
  static const String shareDirectoryName = 'quark_app_log_share';

  /// The file being appended to. The one rotated out sits beside it with a
  /// `.1` suffix, so the log never takes more than twice [maxFileBytes].
  static const String fileName = 'app.log';

  /// How big [fileName] grows before it is rotated out.
  static const int maxFileBytes = 512 * 1024;

  /// Hard cap on the UTF-8 byte size of a shared or saved log, matching the
  /// two-file on-disk rotation budget.
  static const int maxShareBytes = maxFileBytes * 2;

  /// The name the log is offered under when the user saves or shares it.
  static const String exportFileName = 'quark-app-logs.txt';

  /// Subject line handed to the system share menu (used by email apps).
  static const String shareSubject = 'Quark app logs';

  /// Support address named in plain words in the log preview dialog.
  static const String supportEmail = 'support@autobutler.org';

  /// The longest single entry, stack trace included. The rest is cut.
  static const int maxEntryChars = 8 * 1024;
}
