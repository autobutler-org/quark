import 'dart:ui';

import 'package:quark/utils/app_log_share_io.dart'
    if (dart.library.js_interop) 'package:quark/utils/app_log_share_web.dart'
    as platform;
import 'package:quark/utils/file_viewer_actions.dart';

/// Whether this device can hand the scrubbed app logs to another app through
/// the system share menu (#4927): Android, iOS, macOS and Windows. False on
/// the web (which keeps no log) and on Linux (whose share menu takes only
/// text).
bool get canShareAppLogs => hasFileShareMenu;

/// Writes the scrubbed [text] to a temporary `quark-app-logs.txt` file and
/// opens the system share menu so the user can send it with their own email
/// or messaging app (#4927), anchored at [origin] on an iPad.
///
/// Callers pass `AppLog.readForSharing()` output, never the raw log file on
/// disk. Throws when the share menu is unavailable or fails.
Future<void> shareAppLogs(String text, {required Rect origin}) =>
    platform.shareAppLogsPlatform(text, origin: origin);
