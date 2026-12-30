import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_bar_icon_button.dart';
import '../core/quark_loader.dart';
import '../models/chat_attachment_item.dart';
import '../models/chat_link_preview_item.dart';
import '../models/chat_permission.dart';
import '../models/chat_voice_recording_item.dart';
import '../theme/quark_tokens.dart';
import 'chat_attachment_tile.dart';
import 'chat_emoji.dart';
import 'chat_emoji_picker.dart';
import '../models/chat_sticker_item.dart';
import 'chat_links.dart';
import 'chat_mentions.dart';
import 'quark_emoji_suggestions.dart';
import 'quark_link_preview_card.dart';
import 'quark_mention_suggestions.dart';
import 'quark_message_composer/composer_action.dart';
import 'quark_message_composer/composer_action_button.dart';
import 'quark_message_composer/voice_record_button.dart';
import 'quark_message_composer/voice_recording_bar.dart';

/// The field under a message list where a message is written and sent.
///
/// The field is a rounded [fieldHeight] box with 16 px text, which a phone's
/// browser does not zoom into on focus, beside a send button as tall (#4232).
/// The height is the 48 dp minimum touch target, so the field and the button
/// are each one comfortable tap.
/// It grows with what is typed, up to [maxLines], then scrolls. On a
/// desktop, including a desktop browser, Enter sends and Shift+Enter starts a new line; on a
/// phone, Enter starts a new line and the send button sends. The send button
/// is there on every platform. Enter never sends while an input method is
/// still composing, since that Enter confirms the composition. What is sent is trimmed, a blank message is
/// never sent, and the field clears once [onSend] has been called.
/// [onAttach] is separate: it asks the caller to pick a file. The caller
/// hands it back as [attachment], drawn as a `ChatAttachmentTile` above the
/// field with an x that calls [onRemoveAttachment] (#5198). While it is
/// there, send is on with the field empty, and [onSend] gets the text, blank
/// or not, as the file's caption. [isSendingAttachment] swaps the x for a
/// loader and turns send off while the caller uploads it. With
/// [onAttachMedia] as well, the attach button opens a menu of the two
/// sources, File and Photo or video, rather than calling [onAttach] itself.
///
/// [onNewPoll] and [onPlanEvent] add a poll button, which opens a menu of
/// the two where both are set (#5639).
///
/// Where the buttons would leave the field narrower than [minFieldWidth], as
/// on a phone or beside a chat's side panels, all but Send and the
/// microphone move into one More menu with their names (#5853).
///
/// With [onStartRecording] (#5837), a microphone takes Send's place while the
/// field is empty, there is no [attachment], and the user may attach files. A
/// tap fires it for a hands-free recording. While [recording] is set, a bar
/// with the time, the level, Discard ([onDiscardRecording]) and Send
/// ([onSendRecording]) takes the field's place. On a touch screen a finger
/// can hold the microphone instead: letting go sends, sliding away discards,
/// and sliding up carries on hands-free, as does letting go within
/// [minHold]. On a keyboard, focus goes to Send when recording starts and
/// back to the field when it ends.
///
/// The field is replaced by a sentence saying why the user can't write, for
/// two reasons of the channel's own and one of the caller's, first match
/// wins:
///
/// - [permissions] lacks [ChatPermission.readMessages]: [notMemberReason],
///   for someone who manages the channel without being in the conversation.
/// - [permissions] lacks [ChatPermission.sendMessages]: [noSendReason], which
///   lasts until someone changes the user's permissions.
/// - [isWaitingForKey]: [waitingForKeyReason], which resolves itself once a
///   member shares the channel key. The caller explains the wait, and what
///   to do about it, with a `QuarkEncryptionNotice` above.
/// - [disabledReason], any other sentence the caller composes.
///
/// With [mentionNames], typing `@` at the start of a word opens a
/// `QuarkMentionSuggestions` above the field with the members whose names
/// start with what follows (#2623). A tap on one, or Tab, or Enter where
/// Enter sends, puts `@name` and a space in the text; the arrow keys move
/// through the list and Escape closes it until another `@` is typed. Every
/// `@name` in the field that names a member is drawn as a mention, so a
/// mention that will reach someone looks different from one that won't. What
/// is sent is still the plain text, `@name` included. When [permissions]
/// holds [ChatPermission.mentionEveryone], `everyone` is offered first and
/// `@everyone` is drawn as a mention too (#4293); readers decide for
/// themselves whether to honor it, so leaving it out is a convenience.
///
/// A member with a nickname in [mentionLabels] (#5386) is offered, written and
/// drawn by it, and typing either name finds them. Only the field shows it:
/// [initialText], [onChanged] and [onSend] all carry the name in
/// [mentionNames], and [maxLength] counts that text.
///
/// Beside the attach button sits an emoji button on every platform (#4409),
/// opening `ChatEmojiPicker` to insert an emoji at the cursor and return
/// focus to the field; on desktop platforms the picker stays open so several
/// emoji can be added in a row until Escape, Close, or a click outside
/// dismisses it. Typing `:` followed by two or more shortcode characters at
/// the start of a word opens a `QuarkEmojiSuggestions` above the field with
/// arrow-key, Tab, Enter, tap, and Escape handling, and completing a known
/// `:name:` converts it into the emoji on the spot. Shortcodes inside inline
/// code spans or fenced code blocks are left untouched.
///
/// The household's own emoji (#5366), [householdEmoji], are the picker's first
/// group and are suggested like the rest. One goes in as the text `:name:`,
/// which is what is sent; the message list draws the picture. [onAddEmoji] and
/// [onRemoveEmoji] put "Add emoji" and "Remove" on that group, and the picker
/// follows [householdEmoji] while it is open.
///
/// With [onSendSticker], that picker also has a Stickers tab (#4410). A tap
/// on a sticker closes the picker and hands the sticker to [onSendSticker]
/// straight away, as a message of its own; what is in the field stays
/// there. While slow mode holds the user back the picker has no Stickers
/// tab, since the send would be refused.
///
/// With [alsoToChannel] and [onAlsoToChannelChanged] both set, a checkbox
/// under the field reads "Also send to channel" (#4350). It is the caller's
/// value: ticking it calls [onAlsoToChannelChanged] and changes nothing here,
/// and the caller decides what a send with it on means and when it resets.
/// A side conversation's composer offers it; a channel's never does.
///
/// With [slowModeUntil] in the future, the channel's slow mode is holding the
/// user back (#4434): the field still takes a draft, but the send button is
/// off and Enter keeps the draft, and a line under the field counts down to
/// [slowModeUntil] each second, from [slowModeText]. Once it passes, sending
/// works again without the caller doing anything.
///
/// The text is sent as typed, Markdown and all; the message list formats it
/// (#4408). On a hardware keyboard Ctrl+B (Cmd+B on Apple platforms) wraps
/// the selection in `**` for bold and Ctrl+I (Cmd+I) in `*` for italic,
/// keeping the same text selected; with nothing selected the caret lands
/// between the two markers. There is no toolbar.
///
/// With [onLinkChanged], the composer reports the first web address in the
/// field, found by [ChatLinks.firstIn], each time it changes, and null once
/// there is none, as after a send (#4637). It fetches nothing: the caller
/// decides whether to make a preview, and hands it back as [linkPreview],
/// drawn as a `QuarkLinkPreviewCard` above the field with an x that calls
/// [onRemoveLinkPreview]. A draft restored from [initialText] is reported
/// once after the first frame.
///
/// The text controller and focus node are [State] because Flutter needs them
/// to live across rebuilds, as is where the keyboard is in the suggestions,
/// and so is the timer that redraws the slow mode countdown; the outcome
/// leaves through [onSend].
///
/// Key prefixes: `message_composer_field` on the text field,
/// `message_composer_attach` on the attach button, shown when [onAttach]
/// is set and [permissions] allows [ChatPermission.attachFiles] (or
/// [permissions] is null), `message_composer_attach_file` and
/// `message_composer_attach_media` on its menu's entries when
/// [onAttachMedia] is set,
/// `chat_ask` on the poll button when it opens a menu, and `chat_new_poll`
/// and `chat_plan_event` on the menu's entries; with [onNewPoll] alone,
/// `chat_new_poll` on the button,
/// `message_composer_more` on the More button, whose entries keep the keys
/// their buttons have where there is room, with `message_composer_attach_file`
/// for attaching a file,
/// `message_composer_emoji` on the emoji button,
/// `message_composer_deliver_later` on the schedule button when
/// [onScheduleSend] is set (#5499),
/// `message_composer_send` on the send button,
/// `message_composer_record` on the microphone,
/// `message_composer_recording`, `message_composer_record_time`,
/// `message_composer_record_level` and `message_composer_record_discard` on
/// the bar shown while recording,
/// `message_composer_remove_attachment` on the x beside [attachment], whose
/// `ChatAttachmentTile` keys use its id,
/// `message_composer_also_channel` on the "Also send to channel" checkbox,
/// `message_composer_slow_mode` on the slow mode countdown,
/// `message_composer_disabled` on the disabled sentence, and those of
/// `QuarkMentionSuggestions`, `QuarkEmojiSuggestions`, `ChatEmojiPicker`
/// (with `messageId: 'composer'`), and `QuarkLinkPreviewCard`, whose id is
/// `composer`.
///
/// ```dart
/// QuarkMessageComposer(
///   hintText: 'Message #general',
///   permissions: controller.selectedPermissions,
///   isWaitingForKey: controller.isWaitingForKey,
///   mentionNames: controller.mentionNames,
///   onSend: controller.send,
/// );
/// ```
class QuarkMessageComposer extends StatefulWidget {
  /// Creates a composer that hands what is written to [onSend].
  const QuarkMessageComposer({
    required this.onSend,
    this.onScheduleSend,
    this.initialText = '',
    this.onChanged,
    this.hintText = 'Message',
    this.permissions,
    this.isWaitingForKey = false,
    this.disabledReason,
    this.maxLines = 6,
    this.maxLength,
    this.mentionNames = const [],
    this.mentionLabels = const {},
    this.onAttach,
    this.onAttachMedia,
    this.onNewPoll,
    this.onPlanEvent,
    this.alsoToChannel,
    this.onAlsoToChannelChanged,
    this.slowModeUntil,
    this.now = DateTime.now,
    this.onLinkChanged,
    this.linkPreview,
    this.onRemoveLinkPreview,
    this.onSendSticker,
    this.householdEmoji = const {},
    this.onAddEmoji,
    this.onRemoveEmoji,
    this.attachment,
    this.attachmentThumbnailBuilder,
    this.onRemoveAttachment,
    this.isSendingAttachment = false,
    this.recording,
    this.onStartRecording,
    this.onSendRecording,
    this.onDiscardRecording,
    super.key,
  });

  /// Called with the trimmed text when the user sends a message that is not
  /// blank, or, with [attachment] set, with whatever is typed, blank included.
  final ValueChanged<String> onSend;

  /// Called with the trimmed text when the user taps **Deliver later** (#5499).
  /// Returning `true` clears the field once the caller has scheduled the
  /// message; returning `false` (for example when the schedule sheet is
  /// dismissed) keeps what was typed in place. Null hides the button.
  final FutureOr<bool> Function(String text)? onScheduleSend;

  /// Text already written, shown when the composer is created. A later
  /// change to this value does not replace what is in the field; the caller
  /// gives each channel its own composer.
  final String initialText;

  /// Called with the field's text each time it changes, including when a
  /// send clears it. Restoring [initialText] does not call this.
  final ValueChanged<String>? onChanged;

  /// The placeholder in the empty field.
  final String hintText;

  /// What the user may do in the channel. Without
  /// [ChatPermission.sendMessages] the field is replaced by [noSendReason].
  /// Null doesn't check.
  final Set<ChatPermission>? permissions;

  /// Whether the user is waiting for a member to share the channel key, which
  /// replaces the field with [waitingForKeyReason].
  final bool isWaitingForKey;

  /// Any other reason the user cannot write here, composed by the caller.
  /// Non-null shows this sentence in place of the field.
  final String? disabledReason;

  /// Shown to a user without [ChatPermission.readMessages].
  static const String notMemberReason =
      'You are not a member of this conversation';

  /// Shown to a user without [ChatPermission.sendMessages].
  static const String noSendReason =
      'You can read this channel but not send messages in it';

  /// Shown while the user waits for the channel key.
  static const String waitingForKeyReason =
      "You can write here once a member shares this channel's key with you";

  /// How many lines the field grows to before it scrolls.
  final int maxLines;

  /// The longest message that sends, in UTF-16 code units as
  /// [String.length] counts them, measured on the trimmed text. Null has no
  /// limit.
  ///
  /// Within a tenth of it, a counter under the field says how much is left,
  /// key `message_composer_counter`. Past it, the counter gives way to
  /// [overLimitText], key `message_composer_too_long`, the send button turns
  /// off with [tooLongText] as its tooltip, and Enter keeps the draft rather
  /// than sending it.
  final int? maxLength;

  /// The names an `@mention` can resolve to, usually the channel's members,
  /// in the order to suggest them. Empty suggests and styles nothing.
  final List<String> mentionNames;

  /// The nickname to show for each of [mentionNames] that has one.
  final Map<String, String> mentionLabels;

  /// Called when the attach button is pressed. The button does not pick a
  /// file; the caller does. Null hides the button. A non-null callback still
  /// hides it when [permissions] is set and lacks [ChatPermission.attachFiles].
  /// Null [permissions] shows it, the same way null [permissions] leaves send
  /// unchecked.
  final VoidCallback? onAttach;

  /// Called when Photo or video is chosen from the attach button's menu. Set,
  /// the button opens a menu of File, which calls [onAttach], and Photo or
  /// video, which calls this; null, the button calls [onAttach] directly.
  /// Shown only where [onAttach] would show the button. Like [onAttach], it
  /// picks nothing itself.
  final VoidCallback? onAttachMedia;

  /// Called to start a poll. The caller opens the form. Null leaves polls out.
  final VoidCallback? onNewPoll;

  /// Called to plan an event. The caller opens the form. Null leaves events
  /// out.
  final VoidCallback? onPlanEvent;

  /// Whether the "Also send to channel" checkbox is ticked. Null, or a null
  /// [onAlsoToChannelChanged], leaves the checkbox out.
  final bool? alsoToChannel;

  /// Called with the checkbox's new value when it is ticked or cleared.
  final ValueChanged<bool>? onAlsoToChannelChanged;

  /// When the channel's slow mode next lets the user send (#4434). Until
  /// then sending is off and a countdown shows under the field. Null, or a
  /// time already past, sends as usual.
  final DateTime? slowModeUntil;

  /// The clock [slowModeUntil] is compared with. Tests pass a fake one.
  final DateTime Function() now;

  /// Called with the first web address in the field when it changes, and
  /// with null when the field no longer has one. Null reports nothing.
  final ValueChanged<Uri?>? onLinkChanged;

  /// The preview to show above the field, made by the caller for the address
  /// [onLinkChanged] reported. Null shows none.
  final ChatLinkPreviewItem? linkPreview;

  /// Called when the x on [linkPreview]'s card is pressed. Null leaves the x
  /// out.
  final VoidCallback? onRemoveLinkPreview;

  /// Called with a sticker picked from the emoji picker's Stickers tab, to
  /// send it as a message of its own. Null leaves the tab out.
  final ValueChanged<ChatStickerItem>? onSendSticker;

  /// The household's own emoji by name, each with a picture already on this
  /// device.
  final Map<String, ImageProvider> householdEmoji;

  /// Called when "Add emoji" is tapped in the picker, which stays open. Null
  /// leaves the button out.
  final VoidCallback? onAddEmoji;

  /// Called with the name of a household emoji to remove, picked in the
  /// picker, which stays open. Null leaves "Remove" out.
  final ValueChanged<String>? onRemoveEmoji;

  /// A file picked to go with the next send, shown above the field. Null
  /// shows none and keeps a blank message from sending.
  final ChatAttachmentItem? attachment;

  /// Builds [attachment]'s preview, as `ChatAttachmentTile.thumbnailBuilder`.
  final Widget? Function(BuildContext context, ChatAttachmentItem item)?
  attachmentThumbnailBuilder;

  /// Called when the x beside [attachment] is pressed. Null leaves the x out.
  final VoidCallback? onRemoveAttachment;

  /// Whether [attachment] is uploading. A `QuarkLoader` takes the place of
  /// the x and send is off until the caller clears it.
  final bool isSendingAttachment;

  /// The voice message being recorded, shown in place of the field. Null when
  /// none is.
  final ChatVoiceRecordingItem? recording;

  /// Called to start recording a voice message. The caller sets [recording]
  /// once it does. Null leaves the microphone out.
  final VoidCallback? onStartRecording;

  /// Called to stop recording and send it.
  final VoidCallback? onSendRecording;

  /// Called to stop recording and throw it away.
  final VoidCallback? onDiscardRecording;

  /// The shortest recording letting go of the microphone sends. A shorter one
  /// was a slow tap, so it carries on hands-free as a tap does.
  static const Duration minHold = Duration(milliseconds: 500);

  /// The countdown under the field and the send button's tooltip while slow
  /// mode holds the user back for [remaining], such as "Slow mode is on. You
  /// can send again in 42s." or "... in 4m 05s."
  static String slowModeText(Duration remaining) {
    final seconds = remaining.inMilliseconds <= 0
        ? 0
        : (remaining.inMilliseconds + 999) ~/ 1000;
    String two(int n) => n.toString().padLeft(2, '0');
    final wait = seconds < 60
        ? '${seconds}s'
        : seconds < 3600
        ? '${seconds ~/ 60}m ${two(seconds % 60)}s'
        : '${seconds ~/ 3600}h ${two(seconds % 3600 ~/ 60)}m';
    return 'Slow mode is on. You can send again in $wait.';
  }

  /// The label of the "Also send to channel" checkbox.
  static const String alsoToChannelLabel = 'Also send to channel';

  /// The height of a one-line field and of the send button: the minimum
  /// touch target.
  static const double fieldHeight = 48;

  /// The narrowest the field gets before the buttons beside it move into the
  /// More menu: a few words to a line.
  static const double minFieldWidth = 260;

  /// Said when Enter is pressed on a blank message, under the field with key
  /// `message_composer_hint`, and as the turned-off send button's tooltip.
  static const String blankHint = 'Type a message to send';

  /// How long [blankHint] stays under the field.
  static const Duration blankHintDuration = Duration(seconds: 4);

  /// The send button's tooltip when the message is longer than [maxLength].
  static const String tooLongText = 'This message is too long to send';

  /// Said under the field when the message is [count] code units longer than
  /// [maxLength].
  static String overLimitText(int count) =>
      '$count characters over the limit. Shorten it to send.';

  @override
  State<QuarkMessageComposer> createState() => _QuarkMessageComposerState();
}

class _QuarkMessageComposerState extends State<QuarkMessageComposer> {
  late final _MentionTextController _text = _MentionTextController()
    ..names = _drawnNames;
  final FocusNode _focus = FocusNode();

  /// Send's focus, which a keyboard is given when a recording starts.
  final FocusNode _sendFocus = FocusNode();

  /// Whether a finger is holding the microphone.
  bool _isHeld = false;

  void _startHold() {
    setState(() => _isHeld = true);
    widget.onStartRecording?.call();
  }

  void _endHold() {
    final recording = widget.recording;
    setState(() => _isHeld = false);
    if (recording == null ||
        recording.isBusy ||
        recording.elapsed < QuarkMessageComposer.minHold) {
      return;
    }
    widget.onSendRecording?.call();
  }

  void _cancelHold() {
    setState(() => _isHeld = false);
    widget.onDiscardRecording?.call();
  }

  void _lockHold() => setState(() => _isHeld = false);

  /// Moves a keyboard's focus with what replaced what it was on. A touch
  /// screen is left alone: focusing the field would open its keyboard.
  void _followRecording() {
    if (FocusManager.instance.highlightMode != FocusHighlightMode.traditional) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        (widget.recording == null ? _focus : _sendFocus).requestFocus();
      }
    });
  }

  /// Whether Enter was pressed on a blank message; typing anything clears it.
  bool _showBlankHint = false;
  Timer? _blankHintTimer;

  /// The suggestion the keyboard is on; typing puts it back on the first.
  int _highlight = 0;

  /// Where the `@` sits whose suggestions Escape closed. They stay closed
  /// until the caret leaves that mention.
  int? _dismissedAt;

  /// Where the `:` sits whose emoji suggestions Escape closed.
  int? _dismissedEmojiAt;

  String _lastText = '';

  /// The first web address [QuarkMessageComposer.onLinkChanged] last heard
  /// of.
  Uri? _lastLink;

  /// Tells the caller when the field's first web address changes.
  void _reportLink() {
    final onLinkChanged = widget.onLinkChanged;
    if (onLinkChanged == null) return;
    final link = ChatLinks.firstIn(_text.text);
    if (link == _lastLink) return;
    _lastLink = link;
    onLinkChanged(link);
  }

  /// [QuarkMessageComposer.householdEmoji] for the open picker, which is on
  /// another route and so doesn't rebuild with this widget.
  late final _household = ValueNotifier(widget.householdEmoji);

  /// Redraws the slow mode countdown each second while it runs.
  Timer? _slowModeTicker;

  /// How long slow mode still holds the user back; zero or less when it
  /// does not.
  Duration get _slowModeLeft {
    final until = widget.slowModeUntil;
    return until == null ? Duration.zero : until.difference(widget.now());
  }

  /// Starts the countdown's ticker while slow mode holds, and stops it once
  /// it does not.
  void _syncSlowModeTicker() {
    if (_slowModeLeft <= Duration.zero) {
      _slowModeTicker?.cancel();
      _slowModeTicker = null;
      return;
    }
    _slowModeTicker ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      _syncSlowModeTicker();
    });
  }

  @override
  void initState() {
    super.initState();
    _syncSlowModeTicker();
    final initial = _shown(widget.initialText, widget.mentionLabels);
    if (initial.isNotEmpty) {
      _text.value = TextEditingValue(
        text: initial,
        selection: TextSelection.collapsed(offset: initial.length),
      );
      _lastText = initial;
      // The caller may rebuild on hearing of it, which it can't mid-build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reportLink();
      });
    }
    _text.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(QuarkMessageComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _text.names = _drawnNames;
    final old = oldWidget.mentionLabels;
    if (!mapEquals(old, widget.mentionLabels)) {
      // After the frame, for the same reason as the picker's below.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _relabel(old, widget.mentionLabels);
      });
    }
    if (!mapEquals(_household.value, widget.householdEmoji)) {
      // After the frame: the picker can't be marked dirty mid-build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _household.value = widget.householdEmoji;
      });
    }
    _syncSlowModeTicker();
    final wasBusy = oldWidget.recording?.isBusy ?? true;
    final recording = widget.recording;
    if (recording == null) _isHeld = false;
    if ((recording == null && oldWidget.recording != null) ||
        (recording != null && wasBusy && !recording.isBusy)) {
      _followRecording();
    }
  }

  /// [QuarkMessageComposer.mentionNames], with `everyone` first for a holder
  /// of [ChatPermission.mentionEveryone].
  List<String> get _mentionNames => ChatMentions.withEveryone(
    widget.mentionNames,
    allowed:
        widget.permissions?.contains(ChatPermission.mentionEveryone) ?? false,
  );

  /// The names drawn as a mention: [_mentionNames] and the nicknames.
  List<String> get _drawnNames => [
    ..._mentionNames,
    ...widget.mentionLabels.values,
  ];

  /// [text], with members named as in [QuarkMessageComposer.mentionNames], as
  /// the field shows it under [labels].
  String _shown(String text, Map<String, String> labels) =>
      ChatMentions.rename(text, labels, others: _mentionNames);

  /// The reverse of [_shown]: the field's [text] as it leaves the composer.
  String _plain(String text, Map<String, String> labels) => ChatMentions.rename(
    text,
    {for (final MapEntry(:key, :value) in labels.entries) value: key},
    others: _mentionNames,
  );

  /// Shows what is in the field under [now] instead of [old], since a nickname
  /// nobody has any more would send as plain text.
  void _relabel(Map<String, String> old, Map<String, String> now) {
    String again(String text) => _shown(_plain(text, old), now);
    final text = again(_text.text);
    if (text == _text.text) return;
    final caret = _text.selection.baseOffset;
    _lastText = text;
    _text.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(
        offset: caret < 0
            ? text.length
            : again(
                _text.text.substring(0, caret),
              ).length.clamp(0, text.length),
      ),
    );
  }

  ChatEmojiShortcodeMatch? _completedShortcode(
    String previous,
    TextEditingValue value,
  ) {
    if (value.composing.isValid) return null;
    final selection = value.selection;
    if (!selection.isValid || !selection.isCollapsed) return null;
    final caret = selection.baseOffset;
    final current = value.text;
    // Backspacing into a literal `:name:` left in the text must not suddenly
    // expand it.
    if (current.length < previous.length &&
        previous.startsWith(current.substring(0, caret)) &&
        previous.endsWith(current.substring(caret))) {
      return null;
    }
    return ChatEmojis.completeShortcodeBefore(current, caret);
  }

  void _onTextChanged() {
    final value = _text.value;
    final current = value.text;
    if (current != _lastText) {
      final previous = _lastText;
      var next = current;
      final completed = _completedShortcode(previous, value);
      if (completed != null) {
        next = current.replaceRange(
          completed.start,
          completed.end,
          completed.emoji,
        );
      }
      _lastText = next;
      if (completed != null) {
        _text.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(
            offset: completed.start + completed.emoji.length,
          ),
        );
      }
      _highlight = 0;
      widget.onChanged?.call(_plain(next, widget.mentionLabels));
      _reportLink();
    }
    if (ChatMentions.queryAt(_text.text, _text.selection.baseOffset) == null) {
      _dismissedAt = null;
    }
    if (ChatEmojis.queryAt(_text.text, _text.selection.baseOffset) == null) {
      _dismissedEmojiAt = null;
    }
    if (_showBlankHint && _text.text.trim().isNotEmpty) {
      setState(() => _showBlankHint = false);
    }
  }

  /// The mention being typed at the caret and the names to offer for it, or
  /// null when there is nothing to suggest.
  ({int start, List<String> names})? _suggestions() {
    final selection = _text.selection;
    if (_mentionNames.isEmpty || !selection.isValid || !selection.isCollapsed) {
      return null;
    }
    final query = ChatMentions.queryAt(_text.text, selection.baseOffset);
    if (query == null || query.start == _dismissedAt) return null;
    final names = ChatMentions.matching(
      _mentionNames,
      query.query,
      labels: widget.mentionLabels,
    );
    return names.isEmpty ? null : (start: query.start, names: names);
  }

  /// The `:shortcode` being typed at the caret and its emoji suggestions, or
  /// null when nothing should be offered.
  ({int start, List<ChatEmojiSuggestion> items})? _emojiSuggestions() {
    final selection = _text.selection;
    if (!selection.isValid || !selection.isCollapsed) return null;
    final query = ChatEmojis.queryAt(_text.text, selection.baseOffset);
    if (query == null || query.start == _dismissedEmojiAt) return null;
    final items = ChatEmojis.matching(
      query.query,
      household: widget.householdEmoji.keys,
    );
    return items.isEmpty ? null : (start: query.start, items: items);
  }

  /// Replaces the mention being typed, from the `@` at [start] to the caret,
  /// with `@name`, or its nickname, and a space.
  void _mention(int start, String name) {
    final text = _text.text;
    final shown = widget.mentionLabels[name] ?? name;
    final head = '${text.substring(0, start)}@$shown ';
    _text.value = TextEditingValue(
      text: '$head${text.substring(_text.selection.baseOffset)}',
      selection: TextSelection.collapsed(offset: head.length),
    );
    _focus.requestFocus();
  }

  /// Inserts [emoji] over the active selection or from [replaceFrom] to the
  /// end of the selection, keeping the caret immediately after it.
  void _insertEmoji(String emoji, {int? replaceFrom}) {
    final text = _text.text;
    final selection = _text.selection;
    final start =
        replaceFrom ?? (selection.isValid ? selection.start : text.length);
    final end = selection.isValid ? selection.end : text.length;
    _text.value = TextEditingValue(
      text: text.replaceRange(start, end, emoji),
      selection: TextSelection.collapsed(offset: start + emoji.length),
    );
  }

  void _pickEmojiSuggestion(int start, ChatEmojiSuggestion suggestion) {
    _insertEmoji(suggestion.emoji, replaceFrom: start);
    _focus.requestFocus();
  }

  Future<void> _openEmojiPicker() async {
    final stayOpen = switch (Theme.of(context).platform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => true,
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => false,
    };
    final onSendSticker = _slowModeLeft > Duration.zero
        ? null
        : widget.onSendSticker;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ValueListenableBuilder(
        valueListenable: _household,
        builder: (_, household, _) => ChatEmojiPicker(
          messageId: 'composer',
          title: 'Emoji',
          onPick: (emoji) {
            _insertEmoji(emoji);
            if (!stayOpen) Navigator.of(dialogContext).pop();
          },
          onPickSticker: onSendSticker == null
              ? null
              : (sticker) {
                  Navigator.of(dialogContext).pop();
                  onSendSticker(sticker);
                },
          householdEmoji: household,
          onAddEmoji: widget.onAddEmoji,
          onRemoveEmoji: widget.onRemoveEmoji,
          onClose: () => Navigator.of(dialogContext).pop(),
        ),
      ),
    );
    if (mounted) _focus.requestFocus();
  }

  /// How many code units [message], as it would be sent, is over [maxLength],
  /// negative when under, and null with no limit.
  int? _overBy(String message) {
    final max = widget.maxLength;
    return max == null ? null : message.length - max;
  }

  @override
  void dispose() {
    _blankHintTimer?.cancel();
    _slowModeTicker?.cancel();
    _household.dispose();
    _text.dispose();
    _focus.dispose();
    _sendFocus.dispose();
    super.dispose();
  }

  void _sendFromEnter() {
    // An input method (Japanese, Chinese, Korean) uses Enter to confirm what
    // it is composing; that Enter is not a send. The send button still sends,
    // since a phone keyboard keeps a composing region while plain typing.
    if (_text.value.composing.isValid) return;
    _send();
  }

  /// Inserts a newline at the caret. Does nothing while an input method is
  /// composing, the same way [_sendFromEnter] does.
  void _insertNewline() {
    if (_text.value.composing.isValid) return;
    final text = _text.text;
    final selection = _text.selection;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    _text.value = TextEditingValue(
      text: '${text.substring(0, start)}\n${text.substring(end)}',
      selection: TextSelection.collapsed(offset: start + 1),
    );
  }

  /// One hardware Enter on the web is delivered twice: the key event, then
  /// the field's input action. The second one has to be ignored, or a send
  /// is followed by the blank hint and Shift+Enter sends the line it just
  /// broke.
  bool _enterHandled = false;

  void _once(VoidCallback action) {
    if (_enterHandled) return;
    _enterHandled = true;
    Future.microtask(() {
      if (mounted) _enterHandled = false;
    });
    action();
  }

  /// Wraps the selection in [marker] on both sides, keeping it selected, or
  /// puts the caret between two of them when nothing is selected. Does
  /// nothing while an input method is composing.
  void _wrapSelection(String marker) {
    final value = _text.value;
    if (value.composing.isValid) return;
    final text = value.text;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    _text.value = TextEditingValue(
      text: text.replaceRange(
        start,
        end,
        '$marker${text.substring(start, end)}$marker',
      ),
      selection: TextSelection(
        baseOffset: start + marker.length,
        extentOffset: end + marker.length,
      ),
    );
  }

  void _send() {
    final message = _plain(_text.text.trim(), widget.mentionLabels);
    if (message.isEmpty && widget.attachment == null) {
      // Enter on a blank message used to do nothing at all (#2502).
      setState(() => _showBlankHint = true);
      _blankHintTimer?.cancel();
      _blankHintTimer = Timer(QuarkMessageComposer.blankHintDuration, () {
        if (mounted) setState(() => _showBlankHint = false);
      });
      return;
    }
    if (widget.isSendingAttachment) return;
    if ((_overBy(message) ?? 0) > 0 || _slowModeLeft > Duration.zero) return;
    widget.onSend(message);
    _text.clear();
    _focus.requestFocus();
  }

  Future<void> _scheduleSend() async {
    final onScheduleSend = widget.onScheduleSend;
    if (onScheduleSend == null) return;
    final message = _plain(_text.text.trim(), widget.mentionLabels);
    if (message.isEmpty && widget.attachment == null) return;
    if (widget.isSendingAttachment || (_overBy(message) ?? 0) > 0) return;
    final scheduled = await onScheduleSend(message);
    if (scheduled && mounted) {
      _text.clear();
      _focus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    // Apple's text fields use Ctrl+B to move the caret back a letter.
    final apple = switch (defaultTargetPlatform) {
      TargetPlatform.macOS || TargetPlatform.iOS => true,
      _ => false,
    };
    final permissions = widget.permissions;
    final reason = permissions == null
        ? null
        : !permissions.contains(ChatPermission.readMessages)
        ? QuarkMessageComposer.notMemberReason
        : !permissions.contains(ChatPermission.sendMessages)
        ? QuarkMessageComposer.noSendReason
        : null;
    final shown =
        reason ??
        (widget.isWaitingForKey
            ? QuarkMessageComposer.waitingForKeyReason
            : widget.disabledReason);

    if (shown != null) {
      return Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Row(
          key: const ValueKey('message_composer_disabled'),
          children: [
            Icon(
              QuarkIcons.lock_outline,
              size: 18,
              color: tokens.mutedForeground,
            ),
            SizedBox(width: tokens.spacingSm),
            Expanded(
              child: Text(
                shown,
                style: TextStyle(color: tokens.mutedForeground),
              ),
            ),
          ],
        ),
      );
    }

    // The top gap keeps the field off whatever the caller puts above it.
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacingSm,
        tokens.spacingSm,
        tokens.spacingSm,
        0,
      ),
      child: ListenableBuilder(
        listenable: _text,
        builder: (context, _) {
          final message = _plain(_text.text.trim(), widget.mentionLabels);
          final overBy = _overBy(message);
          final max = widget.maxLength;
          // One line under the field: on a phone, an error beside a counter
          // squeezes the error into a column a word wide.
          final over = overBy != null && overBy > 0;
          final counter = over || max == null || -overBy! > max ~/ 10
              ? null
              : '${-overBy} characters left';
          // The theme's borders, rounded into a pill around one line.
          final inputTheme = Theme.of(context).inputDecorationTheme;
          InputBorder? round(InputBorder? border) =>
              border is OutlineInputBorder
              ? border.copyWith(
                  borderRadius: BorderRadius.circular(
                    QuarkMessageComposer.fieldHeight / 2,
                  ),
                )
              : border;
          WidgetStateProperty<T?> disabledOr<T>(T disabled, [T? enabled]) =>
              WidgetStateProperty.resolveWith(
                (states) =>
                    states.contains(WidgetState.disabled) ? disabled : enabled,
              );
          final noteStyle = TextStyle(
            color: tokens.mutedForeground,
            fontSize: 12,
          );
          final slowLeft = _slowModeLeft;
          final slowMode = slowLeft > Duration.zero
              ? QuarkMessageComposer.slowModeText(slowLeft)
              : null;
          final recording = widget.recording;
          final sendReason = recording != null
              ? (recording.isBusy ? 'Getting ready' : null)
              : widget.isSendingAttachment
              ? 'Sending the file'
              : message.isEmpty && widget.attachment == null
              ? QuarkMessageComposer.blankHint
              : over
              ? QuarkMessageComposer.tooLongText
              : slowMode;
          final scheduleReason = widget.isSendingAttachment
              ? 'Sending the file'
              : message.isEmpty && widget.attachment == null
              ? QuarkMessageComposer.blankHint
              : over
              ? QuarkMessageComposer.tooLongText
              : null;

          final mentionSuggestions = _suggestions();
          final emojiSuggestions = mentionSuggestions == null
              ? _emojiSuggestions()
              : null;
          final suggestionCount =
              mentionSuggestions?.names.length ??
              emojiSuggestions?.items.length ??
              0;
          final hasSuggestions = suggestionCount > 0;
          final highlightedIndex = hasSuggestions
              ? _highlight % suggestionCount
              : 0;
          final highlightedMention =
              mentionSuggestions?.names[highlightedIndex];
          final highlightedEmoji = emojiSuggestions?.items[highlightedIndex];

          void pick() {
            // As in _sendFromEnter: this Enter belongs to the input method.
            if (_text.value.composing.isValid) return;
            if (mentionSuggestions != null) {
              _mention(mentionSuggestions.start, highlightedMention!);
            } else if (emojiSuggestions != null) {
              _pickEmojiSuggestion(emojiSuggestions.start, highlightedEmoji!);
            }
          }

          void dismissSuggestions() => setState(() {
            if (mentionSuggestions != null) {
              _dismissedAt = mentionSuggestions.start;
            } else if (emojiSuggestions != null) {
              _dismissedEmojiAt = emojiSuggestions.start;
            }
          });

          final linkPreview = widget.linkPreview;
          final attachment = widget.attachment;
          final onRemoveAttachment = widget.onRemoveAttachment;
          final onEnter = hasSuggestions ? pick : _sendFromEnter;
          // Hardware Enter sends on every platform. Shift+Enter inserts a
          // newline. The on-screen keyboard's action is Send, and it takes
          // the same path.
          void onEnterKey({required bool shift}) => _once(() {
            if (shift) {
              _insertNewline();
            } else {
              onEnter();
            }
          });

          final alsoToChannel = widget.alsoToChannel;
          final onAlsoToChannelChanged = widget.onAlsoToChannelChanged;
          final canAttach =
              widget.onAttach != null &&
              (permissions == null ||
                  permissions.contains(ChatPermission.attachFiles));
          final canRecord =
              widget.onStartRecording != null &&
              message.isEmpty &&
              attachment == null &&
              slowMode == null &&
              (permissions == null ||
                  permissions.contains(ChatPermission.attachFiles));
          final onNewPoll = widget.onNewPoll;
          final onPlanEvent = widget.onPlanEvent;
          final attachChoices = [
            if (canAttach) ...[
              ComposerAction(
                id: 'message_composer_attach_file',
                icon: QuarkIcons.insert_drive_file_outlined,
                label: 'File',
                onPressed: widget.onAttach,
              ),
              if (widget.onAttachMedia != null)
                ComposerAction(
                  id: 'message_composer_attach_media',
                  icon: QuarkIcons.photo_library,
                  label: 'Photo or video',
                  onPressed: widget.onAttachMedia,
                ),
            ],
          ];
          final askChoices = [
            if (onNewPoll != null)
              ComposerAction(
                id: 'chat_new_poll',
                icon: QuarkIcons.poll,
                label: 'Poll',
                tooltip: 'New poll',
                onPressed: onNewPoll,
              ),
            if (onPlanEvent != null)
              ComposerAction(
                id: 'chat_plan_event',
                icon: QuarkIcons.calendar_today_outlined,
                label: 'Event',
                tooltip: 'New event',
                onPressed: onPlanEvent,
              ),
          ];
          final emoji = ComposerAction(
            id: 'message_composer_emoji',
            icon: QuarkIcons.add_reaction_outlined,
            label: 'Emoji',
            onPressed: _openEmojiPicker,
          );
          final deliverLater = widget.onScheduleSend == null
              ? null
              : ComposerAction(
                  id: 'message_composer_deliver_later',
                  icon: QuarkIcons.schedule_rounded,
                  label: 'Deliver later',
                  tooltip: scheduleReason,
                  onPressed: scheduleReason == null ? _scheduleSend : null,
                );
          final roomy = [
            if (askChoices.length > 1)
              ComposerAction(
                id: 'chat_ask',
                icon: QuarkIcons.poll,
                label: 'New poll or event',
                choices: askChoices,
              )
            else
              ...askChoices,
            if (canAttach)
              ComposerAction(
                id: 'message_composer_attach',
                icon: QuarkIcons.attach_file,
                label: 'Attach',
                onPressed: widget.onAttach,
                choices: attachChoices.length > 1 ? attachChoices : const [],
              ),
            emoji,
          ];
          final more = ComposerAction(
            id: 'message_composer_more',
            icon: QuarkIcons.add,
            label: 'More',
            choices: [...attachChoices, emoji, ...askChoices, ?deliverLater],
          );
          final buttonCount = roomy.length + (deliverLater == null ? 0 : 1);
          // A tap outside a field closes the keyboard (#4051). The send
          // button, the attach button and a mention are part of the field,
          // so tapping one does not close it only for [_send] to reopen it.
          return TextFieldTapRegion(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (mentionSuggestions != null)
                  Padding(
                    padding: EdgeInsets.only(bottom: tokens.spacingSm),
                    child: QuarkMentionSuggestions(
                      names: mentionSuggestions.names,
                      labels: widget.mentionLabels,
                      highlighted: highlightedMention,
                      onSelect: (name) =>
                          _mention(mentionSuggestions.start, name),
                    ),
                  ),
                if (emojiSuggestions != null)
                  Padding(
                    padding: EdgeInsets.only(bottom: tokens.spacingSm),
                    child: QuarkEmojiSuggestions(
                      suggestions: emojiSuggestions.items,
                      highlighted: highlightedEmoji?.shortcode,
                      householdEmoji: widget.householdEmoji,
                      onSelect: (suggestion) => _pickEmojiSuggestion(
                        emojiSuggestions.start,
                        suggestion,
                      ),
                    ),
                  ),
                if (linkPreview != null)
                  Padding(
                    padding: EdgeInsets.only(bottom: tokens.spacingSm),
                    child: QuarkLinkPreviewCard(
                      id: 'composer',
                      preview: linkPreview,
                      onRemove: widget.onRemoveLinkPreview,
                    ),
                  ),
                if (attachment != null)
                  Padding(
                    padding: EdgeInsets.only(bottom: tokens.spacingSm),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Flexible(
                          child: ChatAttachmentTile(
                            item: attachment,
                            thumbnailBuilder: widget.attachmentThumbnailBuilder,
                          ),
                        ),
                        if (widget.isSendingAttachment)
                          Padding(
                            padding: EdgeInsets.all(tokens.spacingSm),
                            child: const QuarkLoader(size: 20),
                          )
                        else if (onRemoveAttachment != null)
                          QuarkBarIconButton(
                            key: const ValueKey(
                              'message_composer_remove_attachment',
                            ),
                            icon: QuarkIcons.close,
                            tooltip: attachment.voice == null
                                ? 'Remove file'
                                : 'Discard the recording',
                            onPressed: onRemoveAttachment,
                          ),
                      ],
                    ),
                  ),
                LayoutBuilder(
                  builder: (context, constraints) {
                    // Every button is one touch target wide, Send included.
                    final isTight =
                        buttonCount > 1 &&
                        constraints.maxWidth -
                                (buttonCount + 1) *
                                    QuarkMessageComposer.fieldHeight -
                                2 * tokens.spacingSm <
                            QuarkMessageComposer.minFieldWidth;
                    final row = Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        if (recording != null)
                          Expanded(
                            child: VoiceRecordingBar(
                              recording: recording,
                              isHeld: _isHeld,
                              onDiscard: widget.onDiscardRecording,
                            ),
                          )
                        else ...[
                          for (final action in isTight ? [more] : roomy)
                            ComposerActionButton(action: action),
                          SizedBox(width: tokens.spacingSm),
                          Expanded(
                            // Keeps the keyboard up when the buttons around the
                            // field change.
                            key: const ValueKey('message_composer_field_slot'),
                            child: CallbackShortcuts(
                              bindings: {
                                if (hasSuggestions) ...{
                                  const SingleActivator(
                                    LogicalKeyboardKey.arrowDown,
                                  ): () =>
                                      setState(() => _highlight++),
                                  const SingleActivator(
                                    LogicalKeyboardKey.arrowUp,
                                  ): () =>
                                      setState(() => _highlight--),
                                  const SingleActivator(LogicalKeyboardKey.tab):
                                      pick,
                                  const SingleActivator(
                                    LogicalKeyboardKey.escape,
                                  ): dismissSuggestions,
                                },
                                SingleActivator(
                                  LogicalKeyboardKey.keyB,
                                  control: !apple,
                                  meta: apple,
                                ): () =>
                                    _wrapSelection('**'),
                                SingleActivator(
                                  LogicalKeyboardKey.keyI,
                                  control: !apple,
                                  meta: apple,
                                ): () =>
                                    _wrapSelection('*'),
                                const SingleActivator(
                                  LogicalKeyboardKey.enter,
                                  shift: true,
                                ): () =>
                                    onEnterKey(shift: true),
                                const SingleActivator(
                                  LogicalKeyboardKey.numpadEnter,
                                  shift: true,
                                ): () =>
                                    onEnterKey(shift: true),
                                const SingleActivator(
                                  LogicalKeyboardKey.enter,
                                ): () =>
                                    onEnterKey(shift: false),
                                const SingleActivator(
                                  LogicalKeyboardKey.numpadEnter,
                                ): () =>
                                    onEnterKey(shift: false),
                              },
                              child: TextField(
                                key: const ValueKey('message_composer_field'),
                                controller: _text,
                                focusNode: _focus,
                                minLines: 1,
                                maxLines: widget.maxLines,
                                keyboardType: TextInputType.multiline,
                                // Send's default drops focus. The caret stays so the
                                // next message can be typed.
                                onEditingComplete: () => _focus.requestFocus(),
                                onSubmitted: (_) => onEnterKey(
                                  shift:
                                      HardwareKeyboard.instance.isShiftPressed,
                                ),
                                textInputAction: TextInputAction.send,
                                style: const TextStyle(fontSize: 16),
                                decoration: InputDecoration(
                                  isDense: true,
                                  constraints: const BoxConstraints(
                                    minHeight: QuarkMessageComposer.fieldHeight,
                                  ),
                                  contentPadding: EdgeInsets.symmetric(
                                    horizontal: tokens.spacingMd,
                                    // Fills the field's height at one line, so
                                    // its border is level with the buttons.
                                    vertical: 12,
                                  ),
                                  border: round(inputTheme.border),
                                  enabledBorder: round(
                                    over
                                        ? inputTheme.errorBorder
                                        : inputTheme.enabledBorder,
                                  ),
                                  disabledBorder: round(
                                    inputTheme.disabledBorder,
                                  ),
                                  focusedBorder: round(
                                    over
                                        ? inputTheme.focusedErrorBorder
                                        : inputTheme.focusedBorder,
                                  ),
                                  hintText: widget.hintText,
                                ),
                              ),
                            ),
                          ),
                          if (deliverLater != null && !isTight) ...[
                            SizedBox(width: tokens.spacingXs),
                            ComposerActionButton(action: deliverLater),
                            SizedBox(width: tokens.spacingXs),
                          ] else
                            SizedBox(width: tokens.spacingSm),
                        ],
                        // One place for both buttons: the microphone has to stay
                        // mounted while a finger holds it and the bar comes in.
                        KeyedSubtree(
                          key: const ValueKey('message_composer_trailing'),
                          child: (recording == null ? canRecord : _isHeld)
                              ? VoiceRecordButton(
                                  size: QuarkMessageComposer.fieldHeight,
                                  onTap: widget.onStartRecording!,
                                  onHoldStart: _startHold,
                                  onHoldEnd: _endHold,
                                  onHoldCancel: _cancelHold,
                                  onHoldLock: _lockHold,
                                )
                              : IconButton.filled(
                                  key: const ValueKey('message_composer_send'),
                                  focusNode: _sendFocus,
                                  tooltip: sendReason ?? 'Send',
                                  icon: const Icon(QuarkIcons.send_rounded),
                                  // The theme's icon color overrode the filled button's
                                  // own, a slate glyph on the accent at 1.4:1 in dark mode,
                                  // so the glyph is the accent's foreground. Material's
                                  // disabled fill, the text color at 12%, all but vanished
                                  // on a dark page, and the composer is empty most of the
                                  // time: disabled, it is an input outlined in
                                  // [QuarkTokens.outline] with a muted glyph, unlike the
                                  // filled button but 3:1 (#3257).
                                  style: ButtonStyle(
                                    fixedSize: const WidgetStatePropertyAll(
                                      Size.square(
                                        QuarkMessageComposer.fieldHeight,
                                      ),
                                    ),
                                    backgroundColor: disabledOr(tokens.input),
                                    foregroundColor: disabledOr(
                                      tokens.mutedForeground,
                                      tokens.primaryForeground,
                                    ),
                                    side: disabledOr(
                                      BorderSide(color: tokens.outline),
                                    ),
                                  ),
                                  onPressed: sendReason != null
                                      ? null
                                      : recording == null
                                      ? _send
                                      : widget.onSendRecording,
                                ),
                        ),
                      ],
                    );
                    final note = over
                        ? Text(
                            QuarkMessageComposer.overLimitText(overBy),
                            key: const ValueKey('message_composer_too_long'),
                            style: TextStyle(color: tokens.error, fontSize: 12),
                          )
                        : _showBlankHint
                        ? Text(
                            QuarkMessageComposer.blankHint,
                            key: const ValueKey('message_composer_hint'),
                            style: noteStyle,
                          )
                        : slowMode != null
                        ? Text(
                            slowMode,
                            key: const ValueKey('message_composer_slow_mode'),
                            style: noteStyle,
                          )
                        : null;
                    if (recording != null ||
                        (note == null && counter == null)) {
                      return row;
                    }
                    // Under the row, not in the field's decoration: there it
                    // made the field taller, and the buttons at the row's foot
                    // dropped out of line with it (#5985).
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        row,
                        Padding(
                          padding: EdgeInsetsDirectional.only(
                            start:
                                (isTight ? 1 : roomy.length) *
                                    QuarkMessageComposer.fieldHeight +
                                tokens.spacingSm +
                                tokens.spacingMd,
                            top: tokens.spacingXs,
                            end:
                                QuarkMessageComposer.fieldHeight +
                                tokens.spacingSm +
                                tokens.spacingMd,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: note ?? const SizedBox.shrink()),
                              if (counter != null)
                                Text(
                                  counter,
                                  key: const ValueKey(
                                    'message_composer_counter',
                                  ),
                                  style: noteStyle,
                                ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
                if (alsoToChannel != null && onAlsoToChannelChanged != null)
                  CheckboxListTile(
                    key: const ValueKey('message_composer_also_channel'),
                    value: alsoToChannel,
                    onChanged: (value) => onAlsoToChannelChanged(value!),
                    title: const Text(QuarkMessageComposer.alsoToChannelLabel),
                    controlAffinity: ListTileControlAffinity.leading,
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// The composer's text, with each `@name` that names one of [names] drawn as
/// a mention. Only how the text is painted changes; [text] stays as typed.
class _MentionTextController extends TextEditingController {
  /// The names a mention can resolve to.
  List<String> names = const [];

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final mentions = ChatMentions.mentionsIn(text, names);
    if (mentions.isEmpty) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final mentionStyle = ChatMentions.styleOf(QuarkTokens.of(context));
    // The input method's underline, which the default span draws, has to
    // survive beside the mentions: a phone keyboard composes while typing.
    final composing = withComposing && value.isComposingRangeValid
        ? value.composing
        : TextRange.empty;
    final cuts = {
      0,
      text.length,
      for (final mention in mentions) ...[mention.start, mention.end],
      if (composing.isValid) ...[composing.start, composing.end],
    }.toList()..sort();
    return TextSpan(
      style: style,
      children: [
        for (final (index, start) in cuts.indexed.take(cuts.length - 1))
          TextSpan(
            text: text.substring(start, cuts[index + 1]),
            style:
                (mentions.any((m) => m.start <= start && start < m.end)
                        ? mentionStyle
                        : const TextStyle())
                    .merge(
                      composing.start <= start && start < composing.end
                          ? const TextStyle(
                              decoration: TextDecoration.underline,
                            )
                          : null,
                    ),
          ),
      ],
    );
  }
}
