import 'package:quark/models/chat_link_preview.dart';

/// A browser will not let the web app read another site's page, so the web
/// app makes no previews (#4637). It still shows those made elsewhere.
bool get canFetchLinkPreviewsPlatform => false;

/// Always null: see [canFetchLinkPreviewsPlatform].
Future<ChatLinkPreview?> fetchLinkPreviewPlatform(Uri url) async => null;
