/// Makes a link preview on the sender's own device (#4637): the phone and
/// desktop apps fetch the page's title and Open Graph tags and a small copy
/// of its picture, and the message carries them, encrypted, to every reader.
///
/// Only the device writing the message ever contacts the page, and only for
/// an address its user typed or pasted. A reader never does: a preview is
/// drawn from the message alone. The web app makes none, since a browser
/// will not let one site read another's pages, but it shows the previews
/// made elsewhere. No Quark endpoint fetches pages.
///
/// A fetch that is slow, huge, broken or anything but HTML comes back null
/// and is never an error: the message simply has no card.
library;

import 'package:quark/models/chat_link_preview.dart';
import 'package:quark/services/link_preview_fetch_io.dart'
    if (dart.library.js_interop) 'package:quark/services/link_preview_fetch_web.dart'
    as platform;

/// Whether this app makes link previews: true on iOS, Android and desktop,
/// false on the web.
bool get canFetchLinkPreviews => platform.canFetchLinkPreviewsPlatform;

/// The preview of [url], or null when there is none to make.
///
/// api: none
Future<ChatLinkPreview?> fetchLinkPreview(Uri url) =>
    platform.fetchLinkPreviewPlatform(url);
