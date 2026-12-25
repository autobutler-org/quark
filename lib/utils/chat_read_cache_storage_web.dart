/// The web's chat read cache: none, so offline a tab shows only the messages
/// it already loaded (#5430).
library;

import 'package:quark/utils/chat_read_cache_storage.dart';

/// Always null: a browser keeps no chat history. Its code comes from the
/// Quark, so a durable copy there adds exposure without a stronger anchor.
const ChatReadCacheStorage? chatReadCacheStoragePlatform = null;
