import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_channel_resource.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_poll.dart';
import 'package:quark/models/chat_system_notice.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart' show ChatNoticeCategoriesData;

/// The chat message routes (#2418): paging a channel's messages, posting
/// one, editing one (#2426), and deleting one; reacting to one and taking a reaction back
/// (#2426); posting, answering and closing a poll (#3894); and uploading
/// and downloading an attachment's ciphertext (#2425); and the signed-in
/// account's private saved list (#3562).
///
/// Everything here is ciphertext; `ChatMessagesController` encrypts and
/// decrypts. The file key stays inside the message.
class ChatMessagesService with AuthenticatedService {
  ChatMessagesService._();

  /// The one instance, for the [AuthenticatedService] helpers.
  static final ChatMessagesService instance = ChatMessagesService._();

  /// The Quark's cap on one message's ciphertext.
  static const maxCiphertextBytes = 16 << 10;

  /// The most messages one page returns.
  static const maxPage = 200;

  /// A page of channel [channelId]'s messages, oldest first. With [after],
  /// the page starts after that id (0 is the beginning); otherwise it ends
  /// before [before], or at the newest.
  ///
  /// api: GET /api/v1/chat/channels/{id}/messages
  static Future<List<ChatMessage>> fetchMessages(
    int channelId, {
    int? before,
    int? after,
    int? limit,
  }) => _fetchPage(
    _channelUri(channelId, _pageQuery(before, after, limit)),
    'fetch messages of channel $channelId',
  );

  /// A page of the replies in message [rootId]'s side conversation (#4345),
  /// oldest first, with [before], [after] and [limit] as in [fetchMessages].
  ///
  /// api: GET /api/v1/chat/messages/{id}/replies
  static Future<List<ChatMessage>> fetchReplies(
    int rootId, {
    int? before,
    int? after,
    int? limit,
  }) {
    final query = _pageQuery(before, after, limit);
    return _fetchPage(
      _messageUri(
        rootId,
        'replies',
      ).replace(queryParameters: query.isEmpty ? null : query),
      'fetch replies to message $rootId',
    );
  }

  /// A page of channel [channelId]'s side conversations (#4351): each message
  /// with at least one live reply, with its `branch`, newest last reply
  /// first, from [before], the `nextBefore` of the page above. `nextBefore`
  /// is null on the last page.
  ///
  /// api: GET /api/v1/chat/channels/{id}/branches
  static Future<({List<ChatMessage> messages, int? nextBefore})> fetchBranches(
    int channelId, {
    int? before,
  }) async {
    final response = await instance.authenticatedGet(
      _channelUri(channelId, {
        if (before != null) 'before': '$before',
      }, 'branches'),
    );
    throwUnlessOk(response, 'fetch side conversations of channel $channelId');
    final body = _json(response);
    return (
      messages: [
        for (final m in body['messages'] as List? ?? const [])
          ChatMessage.fromJson(m as Map<String, dynamic>),
      ],
      nextBefore: (body['nextBefore'] as num?)?.toInt(),
    );
  }

  /// The query of a page of messages.
  static Map<String, String> _pageQuery(int? before, int? after, int? limit) =>
      {
        if (before != null) 'before': '$before',
        if (after != null) 'after': '$after',
        if (limit != null) 'limit': '$limit',
      };

  /// The messages of the page at [uri].
  ///
  /// api: none
  static Future<List<ChatMessage>> _fetchPage(Uri uri, String context) async {
    final response = await instance.authenticatedGet(uri);
    throwUnlessOk(response, context);
    return [
      for (final m in _json(response)['messages'] as List? ?? const [])
        ChatMessage.fromJson(m as Map<String, dynamic>),
    ];
  }

  /// Posts [ciphertext], encrypted under [keyVersion], and returns the stored
  /// message. A [clientMessageId] the Quark already has from this account in
  /// this channel returns that message instead of storing a second one. With
  /// [poll], the message is a poll with its settings. [attachmentIds], when
  /// passed, names files already uploaded to this channel; the Quark binds
  /// them to the message. The name, the media type and the key stay inside
  /// [ciphertext]. With [rootId], the message is a reply in that message's
  /// side conversation (#4345), sealed under `ChatCrypto.messageAad`'s v2 tag.
  ///
  /// api: POST /api/v1/chat/channels/{id}/messages
  static Future<ChatMessage> postMessage(
    int channelId,
    int keyVersion,
    Uint8List ciphertext, {
    String? clientMessageId,
    List<String>? attachmentIds,
    ChatPoll? poll,
    int? rootId,
  }) async {
    final response = await instance.authenticatedPost(
      _channelUri(channelId),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(
        postMessageBody(
          keyVersion: keyVersion,
          ciphertext: ciphertext,
          clientMessageId: clientMessageId,
          attachmentIds: attachmentIds,
          poll: poll,
          rootId: rootId,
        ),
      ),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final serverText = serverErrorText(response.body);
      final retryAfter = response.statusCode == 429
          ? _parseRetryAfter(response.headers['retry-after'])
          : null;
      throw ChatPostException(
        response.statusCode,
        retryAfter: retryAfter,
        serverMessage: serverText is String ? serverText : null,
        context: 'post to channel $channelId',
      );
    }
    return ChatMessage.fromJson(_json(response));
  }

  /// Parses an integer-seconds `Retry-After` header value into a [Duration],
  /// or null when absent or unparseable.
  static Duration? _parseRetryAfter(String? raw) {
    if (raw == null) return null;
    final seconds = int.tryParse(raw.trim());
    if (seconds == null || seconds <= 0) return null;
    return Duration(seconds: seconds);
  }

  /// The JSON object [postMessage] sends.
  ///
  /// [attachmentIds] is left out when it is null, so a post that names no
  /// files has the same body as before. Each id is 64 lowercase hex
  /// characters. The Quark reads them to bind uploads; it does not read
  /// [ciphertext].
  static Map<String, Object?> postMessageBody({
    required int keyVersion,
    required Uint8List ciphertext,
    String? clientMessageId,
    List<String>? attachmentIds,
    ChatPoll? poll,
    int? rootId,
  }) => {
    'keyVersion': keyVersion,
    'ciphertext': base64Encode(ciphertext),
    'clientMessageId': ?clientMessageId,
    'attachmentIds': ?attachmentIds,
    'poll': ?poll?.settingsJson(),
    'rootId': ?rootId,
  };

  /// Uploads [body] as attachment [id] on channel [channelId].
  ///
  /// [body] is a `Stream<List<int>>` or a `List<int>` of ciphertext.
  /// `PUT /api/v1/chat/channels/{channelId}/attachments/{id}` with
  /// `application/octet-stream`. A list is sent in slices: a [Uint8List] is
  /// viewed, not copied, and any other list is copied one slice at a time, so
  /// the file is not held in a second buffer. Returns the stored `byteSize`.
  ///
  /// api: PUT /api/v1/chat/channels/{id}/attachments/{attachmentId}
  static Future<int> putAttachment(
    int channelId,
    String id,
    Object body,
  ) async {
    final request =
        _UploadRequest('PUT', _attachmentUri(channelId, id), _uploadBody(body))
          ..headers['Content-Type'] = 'application/octet-stream'
          ..contentLength = body is List<int> ? body.length : null;
    final response = await instance.authenticatedSend(request);
    // The answer is the stored id and byte size, a few dozen bytes, not the
    // file that was just uploaded.
    final wrapped = await http.Response.fromStream(response);
    // A 5xx carries a diagnostic, host paths included, not copy (#4050).
    if (wrapped.statusCode < 200 || wrapped.statusCode >= 300) {
      final serverText = wrapped.statusCode < 500
          ? serverErrorText(wrapped.body)
          : null;
      throw ChatPostException(
        wrapped.statusCode,
        serverMessage: serverText is String ? serverText : null,
        context: 'upload attachment $id to channel $channelId',
      );
    }
    final decoded = jsonDecode(wrapped.body);
    final size = decoded is Map<String, dynamic> ? decoded['byteSize'] : null;
    if (size is! int) {
      throw const FormatException('attachment upload answered with no size');
    }
    return size;
  }

  /// Downloads the ciphertext of attachment [id] on channel [channelId].
  ///
  /// `GET` on the same path as [putAttachment]. The body is not collected
  /// into one buffer. Pass [sink] and each chunk is added to it; the returned
  /// stream is then empty, because the bytes already went to [sink]. Without
  /// [sink], the returned stream is the body. The caller must read or drain
  /// it. A test may collect a small file from that stream.
  ///
  /// api: GET /api/v1/chat/channels/{id}/attachments/{attachmentId}
  static Future<Stream<List<int>>> getAttachment(
    int channelId,
    String id, {
    StreamSink<List<int>>? sink,
  }) async {
    final response = await instance.authenticatedSend(
      http.Request('GET', _attachmentUri(channelId, id)),
    );
    final status = response.statusCode;
    if (status < 200 || status >= 300) {
      final wrapped = await http.Response.fromStream(response);
      throwUnlessOk(wrapped, 'download attachment $id of channel $channelId');
    }
    if (sink != null) {
      await for (final chunk in response.stream) {
        sink.add(chunk);
      }
      return const Stream<List<int>>.empty();
    }
    return response.stream;
  }

  /// Tells channel [channelId]'s other readers this account is typing
  /// there (#2426). Nothing is stored and nothing of the text is sent.
  ///
  /// api: POST /api/v1/chat/channels/{id}/typing
  static Future<void> sendTyping(int channelId) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/chat/channels/$channelId/typing'),
    );
    throwUnlessOk(response, 'say typing in channel $channelId');
  }

  /// Replaces this account's message [messageId] with [ciphertext], encrypted
  /// under [keyVersion], and returns the edited row, which carries no
  /// reactions (#2426).
  ///
  /// api: PUT /api/v1/chat/messages/{id}
  static Future<ChatMessage> editMessage(
    int messageId,
    int keyVersion,
    Uint8List ciphertext,
  ) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/chat/messages/$messageId'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'keyVersion': keyVersion,
        'ciphertext': base64Encode(ciphertext),
      }),
    );
    throwUnlessOk(response, 'edit message $messageId');
    return ChatMessage.fromJson(_json(response));
  }

  /// Moves the signed-in account's read marker in the side conversation of
  /// message [rootId] up to reply [messageId] (#4349). The Quark never moves
  /// it backward: an id at or before the marker answers with the marker as
  /// it stands.
  ///
  /// api: PUT /api/v1/chat/messages/{id}/read
  static Future<ChatReadMarker> markBranchRead(
    int rootId,
    int messageId,
  ) async {
    final response = await instance.authenticatedPut(
      _messageUri(rootId, 'read'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'messageId': messageId}),
    );
    throwUnlessOk(response, 'mark side conversation $rootId read');
    return ChatReadMarker.fromJson(_json(response));
  }

  /// Puts message [messageId] on the signed-in account's saved list
  /// (#3562), or with [saved] false takes it off. The Quark keeps which
  /// message, never its text.
  ///
  /// api: PUT /api/v1/chat/messages/{id}/saved
  /// api: DELETE /api/v1/chat/messages/{id}/saved
  static Future<void> setSaved(int messageId, {required bool saved}) async {
    final uri = _messageUri(messageId, 'saved');
    final response = saved
        ? await instance.authenticatedPut(uri)
        : await instance.authenticatedDelete(uri);
    throwUnlessOk(response, '${saved ? 'save' : 'unsave'} message $messageId');
  }

  /// A page of the signed-in account's saved list (#3562), most recently
  /// saved first, from [before], the `nextBefore` of the page above.
  /// `nextBefore` is null on the last page; a page may be short and still
  /// have one after it.
  ///
  /// api: GET /api/v1/chat/saved
  static Future<({List<ChatSavedMessage> saved, int? nextBefore})> fetchSaved({
    int? before,
  }) async {
    final response = await instance.authenticatedGet(
      apiBaseUri
          .resolve('$apiBasePath/chat/saved')
          .replace(
            queryParameters: before == null ? null : {'before': '$before'},
          ),
    );
    throwUnlessOk(response, 'fetch saved messages');
    final body = _json(response);
    return (
      saved: [
        for (final s in body['saved'] as List? ?? const [])
          ChatSavedMessage.fromJson(s as Map<String, dynamic>),
      ],
      nextBefore: (body['nextBefore'] as num?)?.toInt(),
    );
  }

  /// Lists channel [channelId]'s live pinned messages (#5498), most recently
  /// pinned first, up to `maxPins` (25). Each message stays ciphertext for
  /// this device to open under the channel key.
  ///
  /// api: GET /api/v1/chat/channels/{id}/pins
  static Future<({List<ChatPinnedMessage> pins, int maxPins})> fetchPins(
    int channelId,
  ) async {
    final response = await instance.authenticatedGet(
      _channelUri(channelId, null, 'pins'),
    );
    throwUnlessOk(response, 'fetch pinned messages of channel $channelId');
    final body = _json(response);
    return (
      pins: [
        for (final p in body['pins'] as List? ?? const [])
          ChatPinnedMessage.fromJson(p as Map<String, dynamic>),
      ],
      maxPins: (body['maxPins'] as num?)?.toInt() ?? 25,
    );
  }

  /// Pins message [messageId] in channel [channelId] (#5498) and returns the
  /// stored pinned entry. At 25 pins, the Quark refuses a new pin with 409.
  ///
  /// api: POST /api/v1/chat/channels/{id}/pins
  static Future<ChatPinnedMessage> pinMessage(
    int channelId,
    int messageId,
  ) async {
    final response = await instance.authenticatedPost(
      _channelUri(channelId, null, 'pins'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'messageId': messageId}),
    );
    throwUnlessOk(response, 'pin message $messageId in channel $channelId');
    return ChatPinnedMessage.fromJson(_json(response));
  }

  /// Unpins message [messageId] in channel [channelId] (#5498).
  ///
  /// api: DELETE /api/v1/chat/channels/{id}/pins/{messageId}
  static Future<void> unpinMessage(int channelId, int messageId) async {
    final response = await instance.authenticatedDelete(
      _channelUri(channelId, null, 'pins/$messageId'),
    );
    throwUnlessOk(response, 'unpin message $messageId in channel $channelId');
  }

  /// Lists channel [channelId]'s standing resources (#5538), most recently
  /// attached first, up to `maxResources` (25). Each entry stays sealed for
  /// this device to open under the channel key.
  ///
  /// api: GET /api/v1/chat/channels/{id}/resources
  static Future<({List<ChatChannelResource> resources, int maxResources})>
  listResources(int channelId) async {
    final response = await instance.authenticatedGet(
      _channelUri(channelId, null, 'resources'),
    );
    throwUnlessOk(response, 'list resources of channel $channelId');
    final body = _json(response);
    return (
      resources: [
        for (final r in body['resources'] as List? ?? const [])
          ChatChannelResource.fromJson(r as Map<String, dynamic>),
      ],
      maxResources: (body['maxResources'] as num?)?.toInt() ?? 25,
    );
  }

  /// Attaches a sealed standing resource to channel [channelId] (#5538). At
  /// 25 resources, the Quark refuses a new resource with 409.
  ///
  /// api: POST /api/v1/chat/channels/{id}/resources
  static Future<ChatChannelResource> addResource(
    int channelId, {
    required int keyVersion,
    required Uint8List ciphertext,
    required Uint8List nonce,
    Uint8List? signature,
    Uint8List? signingPubKey,
  }) async {
    final response = await instance.authenticatedPost(
      _channelUri(channelId, null, 'resources'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'keyVersion': keyVersion,
        'ciphertext': base64Encode(ciphertext),
        'nonce': base64Encode(nonce),
        if (signature != null) 'signature': base64Encode(signature),
        if (signingPubKey != null) 'signingPubKey': base64Encode(signingPubKey),
      }),
    );
    throwUnlessOk(response, 'attach resource to channel $channelId');
    return ChatChannelResource.fromJson(_json(response));
  }

  /// Removes standing resource [resourceId] from channel [channelId] (#5538)
  /// without modifying or deleting the underlying file or album.
  ///
  /// api: DELETE /api/v1/chat/channels/{id}/resources/{resourceId}
  static Future<void> removeResource(int channelId, int resourceId) async {
    final response = await instance.authenticatedDelete(
      _channelUri(channelId, null, 'resources/$resourceId'),
    );
    throwUnlessOk(
      response,
      'remove resource $resourceId from channel $channelId',
    );
  }

  /// Lists the household's chat channel areas (#3560, #5536) in display order
  /// and whether the signed-in account may manage areas.
  ///
  /// api: GET /api/v1/chat/areas
  static Future<({List<ChatChannelArea> areas, bool canManage})>
  fetchAreas() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/chat/areas'),
    );
    if (response.statusCode == 404) {
      return (areas: const <ChatChannelArea>[], canManage: false);
    }
    throwUnlessOk(response, 'list chat areas');
    final body = _json(response);
    return (
      areas: [
        for (final a in body['areas'] as List? ?? const [])
          ChatChannelArea.fromJson(a as Map<String, dynamic>),
      ],
      canManage: body['canManage'] as bool? ?? false,
    );
  }

  /// Creates a new household chat channel area (#3560, #5536) at the next
  /// display position.
  ///
  /// api: POST /api/v1/chat/areas
  static Future<ChatChannelArea> createArea(String name) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/chat/areas'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name}),
    );
    if (response.statusCode == 409) {
      throw const ApiException(409, 'create a chat area');
    }
    throwUnlessOk(response, 'create a chat area');
    return ChatChannelArea.fromJson(_json(response));
  }

  /// Renames household chat channel area [areaId] (#3560, #5536).
  ///
  /// api: PATCH /api/v1/chat/areas/{areaId}
  static Future<ChatChannelArea> renameArea(int areaId, String name) async {
    final response = await instance.authenticatedPatch(
      apiBaseUri.resolve('$apiBasePath/chat/areas/$areaId'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name}),
    );
    if (response.statusCode == 409) {
      throw ApiException(409, 'rename chat area $areaId');
    }
    throwUnlessOk(response, 'rename chat area $areaId');
    return ChatChannelArea.fromJson(_json(response));
  }

  /// Reorders the household's chat channel areas atomically (#3560, #5536).
  ///
  /// api: PUT /api/v1/chat/areas/order
  static Future<List<ChatChannelArea>> reorderAreas(List<int> areaIds) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/chat/areas/order'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'areaIds': areaIds}),
    );
    throwUnlessOk(response, 'reorder chat areas');
    return [
      for (final a in _json(response)['areas'] as List? ?? const [])
        ChatChannelArea.fromJson(a as Map<String, dynamic>),
    ];
  }

  /// Deletes household chat channel area [areaId], leaving its channels
  /// ungrouped (#3560, #5536).
  ///
  /// api: DELETE /api/v1/chat/areas/{areaId}
  static Future<void> deleteArea(int areaId) async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.resolve('$apiBasePath/chat/areas/$areaId'),
    );
    throwUnlessOk(response, 'delete chat area $areaId');
  }

  /// Deletes message [messageId] and returns its tombstone.
  ///
  /// api: DELETE /api/v1/chat/messages/{id}
  static Future<ChatMessage> deleteMessage(int messageId) async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.resolve('$apiBasePath/chat/messages/$messageId'),
    );
    throwUnlessOk(response, 'delete message $messageId');
    return ChatMessage.fromJson(_json(response));
  }

  /// Adds [ciphertext], a reaction encrypted under [keyVersion], to message
  /// [messageId] and returns the stored reaction.
  ///
  /// api: POST /api/v1/chat/messages/{id}/reactions
  static Future<ChatReaction> addReaction(
    int messageId,
    int keyVersion,
    Uint8List ciphertext,
  ) async {
    final response = await instance.authenticatedPost(
      _messageUri(messageId, 'reactions'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'keyVersion': keyVersion,
        'ciphertext': base64Encode(ciphertext),
      }),
    );
    throwUnlessOk(response, 'react to message $messageId');
    return ChatReaction.fromJson(_json(response));
  }

  /// Removes reaction [reactionId].
  ///
  /// api: DELETE /api/v1/chat/reactions/{id}
  static Future<void> deleteReaction(int reactionId) async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.resolve('$apiBasePath/chat/reactions/$reactionId'),
    );
    throwUnlessOk(response, 'remove reaction $reactionId');
  }

  /// Stores [ciphertext], this account's padded answer encrypted under
  /// [keyVersion], as its answer to poll [messageId], and returns it. The
  /// Quark refuses a closed poll, and a second answer to one that doesn't
  /// allow changing it, with a 409 and a sentence of its own.
  ///
  /// api: PUT /api/v1/chat/messages/{id}/answer
  static Future<ChatPollResponse> answerPoll(
    int messageId,
    int keyVersion,
    Uint8List ciphertext,
  ) async {
    final response = await instance.authenticatedPut(
      _messageUri(messageId, 'answer'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'keyVersion': keyVersion,
        'ciphertext': base64Encode(ciphertext),
      }),
    );
    throwUnlessOk(response, 'answer poll $messageId');
    return ChatPollResponse.fromJson(_json(response));
  }

  /// The answers to poll [messageId] this account may see, oldest first, or
  /// not in arrival order when the poll is anonymous.
  ///
  /// api: GET /api/v1/chat/messages/{id}/answers
  static Future<List<ChatPollResponse>> fetchPollAnswers(int messageId) async {
    final response = await instance.authenticatedGet(
      _messageUri(messageId, 'answers'),
    );
    throwUnlessOk(response, 'fetch answers of poll $messageId');
    return [
      for (final a in _json(response)['answers'] as List? ?? const [])
        ChatPollResponse.fromJson(a as Map<String, dynamic>),
    ];
  }

  /// Closes poll [messageId], which only its author may, and returns its
  /// settings and state, without answers.
  ///
  /// api: POST /api/v1/chat/messages/{id}/close
  static Future<ChatPoll> closePoll(int messageId) async {
    final response = await instance.authenticatedPost(
      _messageUri(messageId, 'close'),
    );
    throwUnlessOk(response, 'close poll $messageId');
    return ChatPoll.fromJson(_json(response));
  }

  /// Pages channel [channelId]'s local system notices (#3566, #5551), newest
  /// first, up to 100 per page. Each notice is explicitly unencrypted.
  ///
  /// api: GET /api/v1/chat/channels/{id}/notices
  static Future<
    ({List<ChatSystemNotice> notices, int? nextBefore, bool encrypted})
  >
  listChannelNotices(int channelId, {int? before, int? limit}) async {
    final query = <String, String>{
      if (before != null && before > 0) 'before': '$before',
      if (limit != null && limit > 0) 'limit': '$limit',
    };
    final response = await instance.authenticatedGet(
      _channelUri(channelId, query.isEmpty ? null : query, 'notices'),
    );
    throwUnlessOk(response, 'list system notices of channel $channelId');
    final body = _json(response);
    return (
      notices: [
        for (final n in body['notices'] as List? ?? const [])
          ChatSystemNotice.fromJson(n as Map<String, dynamic>),
      ],
      nextBefore: (body['nextBefore'] as num?)?.toInt(),
      encrypted: body['encrypted'] as bool? ?? false,
    );
  }

  /// Reads household local system notice settings (#3566, #5551).
  ///
  /// api: GET /api/v1/chat/notices/settings
  static Future<ChatSystemNoticeSettings> fetchNoticeSettings() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/chat/notices/settings'),
    );
    throwUnlessOk(response, 'fetch chat system notice settings');
    return ChatSystemNoticeSettings.fromJson(_json(response));
  }

  /// Updates household local system notice settings (#3566, #5551). Admin only.
  ///
  /// api: PUT /api/v1/chat/notices/settings
  static Future<ChatSystemNoticeSettings> updateNoticeSettings({
    required bool enabled,
    required int channelId,
    required ChatNoticeCategoriesData categories,
  }) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/chat/notices/settings'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'enabled': enabled,
        'channelId': channelId,
        'categories': {
          'backup': categories.backup,
          'updates': categories.updates,
          'sharing': categories.sharing,
          'calendar': categories.calendar,
        },
      }),
    );
    throwUnlessOk(response, 'update chat system notice settings');
    return ChatSystemNoticeSettings.fromJson(_json(response));
  }

  /// api: none
  static Uri _messageUri(int messageId, String action) =>
      apiBaseUri.resolve('$apiBasePath/chat/messages/$messageId/$action');

  /// api: none
  static Uri _channelUri(
    int channelId, [
    Map<String, String>? query,
    String path = 'messages',
  ]) => apiBaseUri
      .resolve('$apiBasePath/chat/channels/$channelId/$path')
      .replace(queryParameters: query == null || query.isEmpty ? null : query);

  /// api: none
  static Uri _attachmentUri(int channelId, String id) => apiBaseUri.resolve(
    '$apiBasePath/chat/channels/$channelId/attachments/$id',
  );

  static Map<String, dynamic> _json(http.Response response) =>
      jsonDecode(response.body) as Map<String, dynamic>;
}

/// How many bytes of a list [ChatMessagesService.putAttachment] hands the
/// socket at a time. A slice is a view when the bytes are a [Uint8List].
const int _uploadChunkBytes = 64 * 1024;

/// PUT body that is already a stream. [finalize] does not copy it; the HTTP
/// client reads [body].
class _UploadRequest extends http.BaseRequest {
  _UploadRequest(super.method, super.url, this.body);

  final Stream<List<int>> body;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(body);
  }
}

Stream<List<int>> _uploadBody(Object body) {
  if (body is Stream<List<int>>) return body;
  if (body is Uint8List) return _views(body);
  if (body is List<int>) return _sliceCopies(body);
  throw ArgumentError.value(
    body,
    'body',
    'pass a Stream<List<int>> or a List<int>',
  );
}

Stream<List<int>> _views(Uint8List bytes) {
  if (bytes.isEmpty) return const Stream<List<int>>.empty();
  final slices = <Uint8List>[];
  for (var offset = 0; offset < bytes.length; offset += _uploadChunkBytes) {
    final end = offset + _uploadChunkBytes < bytes.length
        ? offset + _uploadChunkBytes
        : bytes.length;
    slices.add(Uint8List.sublistView(bytes, offset, end));
  }
  return Stream.fromIterable(slices);
}

/// One slice at a time, so [bytes] is not copied into a second full buffer.
Stream<List<int>> _sliceCopies(List<int> bytes) async* {
  for (var offset = 0; offset < bytes.length; offset += _uploadChunkBytes) {
    final end = offset + _uploadChunkBytes < bytes.length
        ? offset + _uploadChunkBytes
        : bytes.length;
    yield bytes.sublist(offset, end);
  }
}
