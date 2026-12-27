import 'package:material_ui/material_ui.dart';

import 'package:quark_icons/quark_icons.dart';

import '../core/quark_dropdown_field.dart';
import '../core/quark_loader.dart';
import '../models/chat_channel_area_item.dart';
import '../models/chat_channel_audience.dart';
import '../theme/quark_tokens.dart';
import 'quark_channel_dialog/channel_privacy_option.dart';

/// Asks for a channel's name and topic, to create a channel or to change
/// one: a title, two text fields, and a submit button.
///
/// It does not close itself. [onSubmit] receives the trimmed name and topic,
/// and [onCancel] fires on the cancel button; the caller that pushed the
/// dialog pops it, usually once the Quark has accepted the name. While that
/// request is out the caller passes [isSubmitting], and a refusal, such as a
/// name another channel has, comes back in as [error], so the dialog stays
/// open with what was typed.
///
/// With [onAudienceChanged] set, as for a new channel, it also asks who can
/// see the channel, and says what each answer means: private, for only the
/// people added from its members, every account on the Quark (#2501), or a
/// noticeboard every account reads and few post on (#5638). Which is picked
/// is the caller's: [audience] in, [onAudienceChanged] out.
///
/// With [onAnonymousChanged] set, as for a new channel, a switch asks
/// whether its members see each other only by alias (#2949), which can't be
/// changed later. Whether it is on is the caller's: [isAnonymous] in,
/// [onAnonymousChanged] out.
///
/// With [onSlowModeChanged] set, as for a channel being edited by someone
/// who manages it, a menu sets its slow mode (#4434): how long each member
/// waits between two posts, from [slowModeChoices], or Off. Which is picked
/// is the caller's: [slowModeSeconds] in, [onSlowModeChanged] out. A value
/// that is not among the choices is offered too, so it is not lost.
///
/// With [onShowHistoryChanged] set, as when editing a channel, a switch asks
/// whether people added later read the messages sent before they joined
/// (#4426). Whether it is on is the caller's: [showHistory] in,
/// [onShowHistoryChanged] out.
///
/// The typed text is [State] because it is the form's own transient input,
/// thrown away when the dialog closes.
///
/// Key prefixes: `channel_dialog_name`, `channel_dialog_topic`,
/// `channel_dialog_area`, `channel_dialog_area_none`,
/// `channel_dialog_area_<id>`, `channel_dialog_private`,
/// `channel_dialog_public`, `channel_dialog_noticeboard`,
/// `channel_dialog_anonymous`,
/// `channel_dialog_slow_mode`, `channel_dialog_slow_mode_<seconds>` on each of
/// its choices, `channel_dialog_history`, `channel_dialog_cancel`, and
/// `channel_dialog_submit`.
///
/// ```dart
/// showDialog<void>(
///   context: context,
///   builder: (ctx) => QuarkChannelDialog(
///     title: 'New channel',
///     submitLabel: 'Create',
///     nameMaxLength: 64,
///     isSubmitting: controller.isSaving,
///     error: saveError,
///     audience: audience,
///     onAudienceChanged: (value) => audience = value,
///     onSubmit: (name, topic) => create(name, topic),
///     onCancel: () => Navigator.of(ctx).pop(),
///   ),
/// );
/// ```
class QuarkChannelDialog extends StatefulWidget {
  /// Creates the dialog titled [title].
  const QuarkChannelDialog({
    required this.title,
    required this.submitLabel,
    required this.onSubmit,
    required this.onCancel,
    this.initialName = '',
    this.initialTopic = '',
    this.nameMaxLength,
    this.topicMaxLength,
    this.isSubmitting = false,
    this.error,
    this.audience = ChatChannelAudience.private,
    this.onAudienceChanged,
    this.isAnonymous = false,
    this.onAnonymousChanged,
    this.slowModeSeconds = 0,
    this.onSlowModeChanged,
    this.showHistory = true,
    this.onShowHistoryChanged,
    this.areas = const [],
    this.selectedAreaId,
    this.onAreaChanged,
    super.key,
  });

  /// What the dialog is for, such as "New channel" or "Edit #design".
  final String title;

  /// The submit button's label, such as "Create" or "Save".
  final String submitLabel;

  /// Called with the trimmed name and topic when the submit button is tapped
  /// or the keyboard's done key is pressed in the name. Never called with an
  /// empty name; the topic may be empty.
  final void Function(String name, String topic) onSubmit;

  /// Called when the cancel button is tapped.
  final VoidCallback onCancel;

  /// The name the field starts with, for an edit. Empty for a new channel.
  final String initialName;

  /// The topic the field starts with.
  final String initialTopic;

  /// The most characters the name accepts, shown as a counter. Null sets no
  /// limit.
  final int? nameMaxLength;

  /// The most characters the topic accepts. Null sets no limit.
  final int? topicMaxLength;

  /// Whether the channel is being saved. Disables both buttons.
  final bool isSubmitting;

  /// A sentence saying why the last attempt was refused, composed by the
  /// caller. Shown under the fields.
  final String? error;

  /// Who the channel is for. Shown only with [onAudienceChanged].
  final ChatChannelAudience audience;

  /// Called with who the channel should be for when an answer is tapped.
  /// Null offers no choice, as when editing a channel.
  final ValueChanged<ChatChannelAudience>? onAudienceChanged;

  /// Whether the channel's members see each other only by alias. Shown only
  /// with [onAnonymousChanged].
  final bool isAnonymous;

  /// Called with whether the channel should be anonymous when the switch is
  /// flipped. Null offers no choice, as when editing a channel, which can't
  /// change it.
  final ValueChanged<bool>? onAnonymousChanged;

  /// The channel's slow mode in seconds, 0 for off. Shown only with
  /// [onSlowModeChanged].
  final int slowModeSeconds;

  /// Called with the slow mode picked, in seconds, 0 for off. Null offers no
  /// choice, as for a new channel, which starts without slow mode.
  final ValueChanged<int>? onSlowModeChanged;

  /// The slow modes the menu offers besides Off, in seconds.
  static const List<int> slowModeChoices = [
    5,
    10,
    30,
    60,
    300,
    900,
    3600,
    21600,
  ];

  /// What the menu calls a slow mode of [seconds]: Off, or how often each
  /// member may post, such as "One message every 5 minutes".
  static String slowModeLabel(int seconds) {
    if (seconds <= 0) return 'Off';
    final (amount, unit) = seconds % 3600 == 0
        ? (seconds ~/ 3600, 'hour')
        : seconds % 60 == 0
        ? (seconds ~/ 60, 'minute')
        : (seconds, 'second');
    final every = amount == 1 ? unit : '$amount ${unit}s';
    return 'One message every $every';
  }

  /// Whether people added to the channel later read the messages sent before
  /// they joined. Shown only with [onShowHistoryChanged].
  final bool showHistory;

  /// Called with whether new members should read earlier messages when the
  /// switch is flipped. Null offers no choice, as for a new channel.
  final ValueChanged<bool>? onShowHistoryChanged;

  /// Household areas available for grouping this channel (#3560). Shown only
  /// when [onAreaChanged] is non-null and [areas] is non-empty.
  final List<ChatChannelAreaItem> areas;

  /// The id of the area currently chosen for this channel, or null for
  /// `None (ungrouped)`.
  final String? selectedAreaId;

  /// Called with the chosen area id, or null for `None (ungrouped)`. Null
  /// hides the area field (as for `general` and direct messages).
  final ValueChanged<String?>? onAreaChanged;

  @override
  State<QuarkChannelDialog> createState() => _QuarkChannelDialogState();
}

class _QuarkChannelDialogState extends State<QuarkChannelDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.initialName,
  );
  late final TextEditingController _topic = TextEditingController(
    text: widget.initialTopic,
  );

  @override
  void dispose() {
    _name.dispose();
    _topic.dispose();
    super.dispose();
  }

  bool get _canSubmit => !widget.isSubmitting && _name.text.trim().isNotEmpty;

  void _submit() {
    if (_canSubmit) widget.onSubmit(_name.text.trim(), _topic.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final onAudienceChanged = widget.onAudienceChanged;
    final onAnonymousChanged = widget.onAnonymousChanged;
    final onSlowModeChanged = widget.onSlowModeChanged;
    final onShowHistoryChanged = widget.onShowHistoryChanged;
    final onAreaChanged = widget.onAreaChanged;
    final selectedAreaValue =
        widget.selectedAreaId != null &&
            widget.areas.any((a) => a.id == widget.selectedAreaId)
        ? widget.selectedAreaId!
        : '';

    return AlertDialog(
      scrollable: true,
      title: Text(widget.title),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('channel_dialog_name'),
              controller: _name,
              autofocus: true,
              maxLength: widget.nameMaxLength,
              decoration: const InputDecoration(
                labelText: 'Name',
                prefixText: '# ',
                border: OutlineInputBorder(),
              ),
              textInputAction: TextInputAction.done,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
            SizedBox(height: tokens.spacingSm),
            TextField(
              key: const ValueKey('channel_dialog_topic'),
              controller: _topic,
              maxLength: widget.topicMaxLength,
              minLines: 1,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Topic (optional)',
                border: OutlineInputBorder(),
              ),
            ),
            if (onAreaChanged != null && widget.areas.isNotEmpty) ...[
              SizedBox(height: tokens.spacingMd),
              QuarkDropdownField<String>(
                key: const ValueKey('channel_dialog_area'),
                labelText: 'Area',
                initialValue: selectedAreaValue,
                items: [
                  const DropdownMenuItem(
                    key: ValueKey('channel_dialog_area_none'),
                    value: '',
                    child: Text('None (ungrouped)'),
                  ),
                  for (final area in widget.areas)
                    DropdownMenuItem(
                      key: ValueKey('channel_dialog_area_${area.id}'),
                      value: area.id,
                      child: Text(area.name),
                    ),
                ],
                onChanged: widget.isSubmitting
                    ? null
                    : (value) => onAreaChanged(
                        value == null || value.isEmpty ? null : value,
                      ),
              ),
            ],
            if (onAudienceChanged != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                'Who can see it',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              SizedBox(height: tokens.spacingXs),
              ChannelPrivacyOption(
                key: const ValueKey('channel_dialog_private'),
                icon: QuarkIcons.lock_outline,
                title: 'Private',
                description:
                    "Only people you add can see it. Add them from Members in "
                    "the channel's settings.",
                isSelected: widget.audience == ChatChannelAudience.private,
                onTap: () => onAudienceChanged(ChatChannelAudience.private),
              ),
              SizedBox(height: tokens.spacingXs),
              ChannelPrivacyOption(
                key: const ValueKey('channel_dialog_public'),
                icon: QuarkIcons.group_outlined,
                title: 'Everyone',
                description:
                    'Every account on this Quark can read and post in it.',
                isSelected: widget.audience == ChatChannelAudience.everyone,
                onTap: () => onAudienceChanged(ChatChannelAudience.everyone),
              ),
              SizedBox(height: tokens.spacingXs),
              ChannelPrivacyOption(
                key: const ValueKey('channel_dialog_noticeboard'),
                icon: QuarkIcons.pinned_message,
                title: 'Noticeboard',
                description:
                    'Every account on this Quark can read it and react. Only '
                    'you, and people you make moderators, can post.',
                isSelected: widget.audience == ChatChannelAudience.noticeboard,
                onTap: () => onAudienceChanged(ChatChannelAudience.noticeboard),
              ),
            ],
            if (onAnonymousChanged != null) ...[
              SizedBox(height: tokens.spacingSm),
              SwitchListTile(
                key: const ValueKey('channel_dialog_anonymous'),
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(QuarkIcons.visibility_off),
                title: const Text('Anonymous'),
                subtitle: const Text(
                  'Members see each other only by an alias. Admins and '
                  'people who manage members still see who is who. This '
                  "can't be changed later.",
                ),
                value: widget.isAnonymous,
                onChanged: onAnonymousChanged,
              ),
            ],
            if (onSlowModeChanged != null) ...[
              SizedBox(height: tokens.spacingMd),
              QuarkDropdownField<int>(
                key: const ValueKey('channel_dialog_slow_mode'),
                labelText: 'Slow mode',
                initialValue: widget.slowModeSeconds,
                items: [
                  for (final seconds in {
                    0,
                    ...QuarkChannelDialog.slowModeChoices,
                    widget.slowModeSeconds,
                  }.toList()..sort())
                    DropdownMenuItem(
                      key: ValueKey('channel_dialog_slow_mode_$seconds'),
                      value: seconds,
                      child: Text(QuarkChannelDialog.slowModeLabel(seconds)),
                    ),
                ],
                onChanged: widget.isSubmitting
                    ? null
                    : (value) => onSlowModeChanged(value ?? 0),
              ),
              SizedBox(height: tokens.spacingXs),
              Text(
                'How often each member may post, replies included. People '
                'who manage the channel or delete messages, and admins, are '
                'exempt.',
                style: TextStyle(color: tokens.mutedForeground),
              ),
            ],
            if (onShowHistoryChanged != null) ...[
              SizedBox(height: tokens.spacingSm),
              SwitchListTile(
                key: const ValueKey('channel_dialog_history'),
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(QuarkIcons.schedule_rounded),
                title: const Text('New members see earlier messages'),
                subtitle: Text(
                  widget.showHistory
                      ? 'People you add can read everything sent here '
                            'before they joined.'
                      : 'People you add see only what is sent after they '
                            'join. Anyone already here keeps what they '
                            'can read.',
                ),
                value: widget.showHistory,
                onChanged: onShowHistoryChanged,
              ),
            ],
            if (error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(error, style: TextStyle(color: tokens.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('channel_dialog_cancel'),
          onPressed: widget.isSubmitting ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('channel_dialog_submit'),
          onPressed: _canSubmit ? _submit : null,
          child: widget.isSubmitting
              ? const QuarkLoader(size: 20)
              : Text(widget.submitLabel),
        ),
      ],
    );
  }
}
