/// Limits the chat composer applies before a message is encrypted (#2503),
/// and chat's other tuning values.
abstract final class ChatConfig {
  /// The most a message's ciphertext may be, mirroring
  /// `chatutil.MaxCiphertextBytes`: past it the Quark refuses the post.
  static const int maxCiphertextBytes = 16 << 10;

  /// What encryption adds to a message: the 24-byte nonce and the 16-byte
  /// tag, as `chatutil.MinCiphertextBytes` counts them.
  static const int ciphertextOverheadBytes = 24 + 16;

  /// The longest message the composer sends, in UTF-16 code units as Dart's
  /// `String.length` counts them. A code unit is at most 3 bytes of UTF-8 (a
  /// surrogate pair is 4 bytes for 2), so anything this long or shorter fits
  /// [maxCiphertextBytes] once encrypted, and the Quark never refuses a
  /// message the composer let through.
  static const int maxMessageLength =
      (maxCiphertextBytes - ciphertextOverheadBytes) ~/ 3;

  /// How long a restart from the cached identity waits to publish the X-Wing
  /// key keys stored before #5244 lack before it opens chat anyway (#5244).
  static const Duration keyPublishTimeout = Duration(seconds: 5);

  /// How often, at most, typing tells the channel so (#2426).
  static const Duration typingInterval = Duration(seconds: 3);

  /// How long someone shows as typing after the last word of it: two
  /// intervals, so one lost on the way doesn't make them flicker.
  static const Duration typingTimeout = Duration(seconds: 6);

  /// How many channels' newest messages the channel list fetches at once for
  /// their previews (#4675), so a long list loads them a few at a time.
  static const int channelPreviewFetches = 4;

  /// How many household emoji (#5366) download at once, so a full set of 200
  /// comes down quickly without crowding out the page's own requests.
  static const int emojiDownloads = 6;

  /// The most characters of a newest message the channel list keeps for its
  /// one-line preview (#4675); the row cuts it shorter still.
  static const int channelPreviewLength = 200;

  /// How many of a channel's newest messages the channel list reads back
  /// through when its previewed message is deleted, for the one before it.
  static const int channelPreviewLookBack = 20;

  /// How long after its last reply a side conversation folds under Quiet in
  /// the channel's list of them (#4351). Folding only hides it there.
  static const Duration quietBranchAfter = Duration(days: 7);

  /// How many decrypted quote-replies tracing back to the same channel message
  /// before the app suggests continuing in a side conversation (#4435).
  static const int branchSuggestionMinReplies = 3;

  /// How near the newest loaded message the latest quote-reply in a chain has
  /// to sit for the channel-wide side-conversation suggestion to appear
  /// (#4435), so older chains fade away once the channel moves on.
  static const int branchSuggestionRecentMessages = 15;

  /// How long the composer's first web address has to stay put before the
  /// sender's device fetches its preview (#4637), so typing an address one
  /// letter at a time fetches once, not for every letter.
  static const Duration linkPreviewDebounce = Duration(milliseconds: 600);

  /// How long a preview fetch, page and picture together, may take before it
  /// gives up quietly and the message has no card.
  static const Duration linkPreviewTimeout = Duration(seconds: 5);

  /// The most of a page a preview fetch reads. The title and Open Graph tags
  /// sit in its head; reading stops there, or here, whichever comes first.
  static const int linkPreviewPageMaxBytes = 256 << 10;

  /// The most of a page's picture a preview fetch downloads before it is
  /// downscaled. A larger one leaves the card without a picture.
  static const int linkPreviewImageSourceMaxBytes = 2 << 20;

  /// The longest side, in pixels, of the picture a preview carries.
  static const int linkPreviewImageMaxDimension = 96;

  /// The most bytes the downscaled picture may be. It travels inside the
  /// encrypted message, which has [maxCiphertextBytes] in all.
  static const int linkPreviewImageMaxBytes = 6 << 10;

  /// The longest page title a preview keeps, in characters.
  static const int linkPreviewTitleMaxLength = 200;

  /// The longest site name a preview keeps, in characters.
  static const int linkPreviewSiteMaxLength = 80;

  /// The longest page description a preview keeps, in characters.
  static const int linkPreviewDescriptionMaxLength = 300;

  /// The most characters the on-device search index keeps (#2429), about
  /// 25,000 short messages. The whole index is held in memory and rewritten
  /// as one file, so it is bounded.
  static const int searchIndexMaxChars = 4 << 20;

  /// How long the search index waits for more messages before it is written,
  /// so a page of history is one write.
  static const Duration searchIndexSaveDelay = Duration(seconds: 2);

  /// The most messages of one channel the native read cache keeps, the newest
  /// ones, and the most a reconnect reads again (#5430).
  static const int readCacheMessagesPerChannel = 500;

  /// How long a channel's cached messages are kept after they were last
  /// written (#5430).
  static const Duration readCacheMaxAge = Duration(days: 30);

  /// The most bytes one account's read cache holds; past it the channels
  /// written longest ago go first (#5430).
  static const int readCacheMaxBytes = 50 << 20;

  /// How long the read cache waits after a change before writing it, so a
  /// burst of messages is one write. A deletion is written at once (#5430).
  static const Duration readCacheSaveDelay = Duration(seconds: 2);

  /// The most messages the native on-device outbox holds across all channels
  /// (#3702).
  static const int outboxMaxEntriesNative = 200;

  /// The most serialized bytes the native on-device outbox holds across all
  /// channels (#3702).
  static const int outboxMaxBytesNative = 4 << 20;

  /// The most messages the web `sessionStorage` outbox holds for one tab
  /// (#3702).
  static const int outboxMaxEntriesWeb = 50;

  /// How long an unconfirmed outbox entry waits before transitioning to
  /// failed so week-old messages never fire unexpectedly (#3702).
  static const Duration outboxExpiry = Duration(days: 7);

  /// Initial backoff delay after a transient outbox send failure (#3702).
  static const Duration outboxBackoffInitial = Duration(seconds: 1);

  /// Maximum backoff delay between transient outbox retries (#3702).
  static const Duration outboxBackoffMax = Duration(seconds: 60);

  /// Maximum outbound posts per second across all channels combined — half of
  /// the Quark's steady-state `ChatWriteRate` (10/s) so flushing a backlog
  /// never trips 429 for other devices or actions (#3702).
  static const int outboxMaxPostsPerSecond = 5;

  /// Maximum ciphertext bytes for one chat attachment, mirroring
  /// `chat.MaxAttachmentBytes` (4 GiB) on the Quark (#2425, #3702).
  static const int maxAttachmentBytes = 4 << 30;

  /// Maximum attachments one chat message may carry, mirroring
  /// `chat.MaxAttachmentsPerMessage` (10) on the Quark (#2425, #3702).
  static const int maxAttachmentsPerMessage = 10;

  /// Minimum free disk space headroom kept on native devices when copying
  /// an attachment into app storage for offline sending (#3702).
  static const int outboxMinFreeDiskBytes = 64 << 20;

  /// Maximum sealed attachment bytes stored per tab in browser
  /// `sessionStorage` on web (#3702).
  static const int outboxAttachmentMaxBytesWeb = 2 << 20;

  /// Chunk size used when streaming staged outbox attachments from storage
  /// (#3702).
  static const int outboxUploadChunkBytes = 64 << 10;

  /// Maximum in-memory delivery receipts retained per session for showing
  /// plain-word "Sent" marks on recently flushed messages (#3702).
  static const int outboxMaxDeliveryReceipts = 200;

  /// Delay past a message's scheduled time after which sending stamps both the
  /// scheduled and actual send times inside the encrypted message (#5499).
  static const Duration scheduledLateThreshold = Duration(minutes: 2);
}
