import 'package:quark/models/chat_message.dart';

/// One voice message of a run `ChatVoicePlayerController` plays (#5838): what
/// it needs to fetch, open and name the message once its channel is closed.
///
/// [file] carries the attachment's key, so a track lives only in memory and is
/// dropped when the run ends.
class ChatVoiceTrack {
  /// The voice message [file] of message [messageId].
  const ChatVoiceTrack({
    required this.channelId,
    required this.messageId,
    required this.author,
    required this.file,
  });

  /// The channel the message is in.
  final int channelId;

  /// The message, for going back to it.
  final int messageId;

  /// The sender's name as the channel showed it when play was pressed.
  final String author;

  /// The recording: its id, key, nonce and length.
  final ChatOpenAttachment file;

  /// How long the recording is, as its sender measured it.
  Duration get duration => file.voice?.duration ?? Duration.zero;
}
