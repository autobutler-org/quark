/// The web's chat search storage: none, so search covers the messages loaded
/// in the tab.
library;

import 'package:quark/utils/chat_search_storage.dart';

/// Always null: a browser keeps no chat text.
const ChatSearchStorage? chatSearchStoragePlatform = null;
