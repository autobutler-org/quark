import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// Asks for the link of a calendar to follow and a name for it (#4885), with
/// one line of help, in the words a person who has only ever been handed
/// "the link" knows.
///
/// It keeps only the text being typed. [onSubmit] gets the trimmed link and
/// name; the name may be empty, for the calendar's own. While [isSubmitting]
/// the button shows a loader and the fields are locked. [error] is the
/// caller's sentence for a refusal. To clear the fields after a follow went
/// through, the caller gives the form a new key.
///
/// Key prefixes: `calendar_follow_link`, `calendar_follow_name`,
/// `calendar_follow_submit` and `calendar_follow_error`.
///
/// ```dart
/// CalendarFollowForm(
///   isSubmitting: following,
///   error: followError,
///   onSubmit: (link, name) => follow(link, name),
/// );
/// ```
class CalendarFollowForm extends StatefulWidget {
  /// Creates the empty form.
  const CalendarFollowForm({
    required this.onSubmit,
    this.isSubmitting = false,
    this.error,
    super.key,
  });

  /// Called with the trimmed link and name when Follow is pressed.
  final void Function(String link, String name) onSubmit;

  /// Whether the Quark is checking the link.
  final bool isSubmitting;

  /// Why the last follow was refused, worded by the caller, or null.
  final String? error;

  /// The help line under the link field.
  static const String help =
      'Paste the link the school, club or other calendar gives you.';

  @override
  State<CalendarFollowForm> createState() => _CalendarFollowFormState();
}

class _CalendarFollowFormState extends State<CalendarFollowForm> {
  final _link = TextEditingController();
  final _name = TextEditingController();

  @override
  void initState() {
    super.initState();
    // The button follows whether there is a link to send.
    _link.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    _link.dispose();
    _name.dispose();
    super.dispose();
  }

  bool get _canSubmit => !widget.isSubmitting && _link.text.trim().isNotEmpty;

  void _submit() {
    if (!_canSubmit) return;
    widget.onSubmit(_link.text.trim(), _name.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('calendar_follow_link'),
          controller: _link,
          enabled: !widget.isSubmitting,
          keyboardType: TextInputType.url,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: 'Link',
            helperText: CalendarFollowForm.help,
            helperMaxLines: 3,
          ),
          onSubmitted: (_) => _submit(),
        ),
        SizedBox(height: tokens.spacingSm),
        TextField(
          key: const ValueKey('calendar_follow_name'),
          controller: _name,
          enabled: !widget.isSubmitting,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(
            labelText: 'Name',
            hintText: 'Leave empty to use the calendar’s own',
          ),
          onSubmitted: (_) => _submit(),
        ),
        if (error != null) ...[
          SizedBox(height: tokens.spacingSm),
          Text(
            error,
            key: const ValueKey('calendar_follow_error'),
            style: TextStyle(color: tokens.error),
          ),
        ],
        SizedBox(height: tokens.spacingSm),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton(
            key: const ValueKey('calendar_follow_submit'),
            onPressed: _canSubmit ? _submit : null,
            child: widget.isSubmitting
                ? const QuarkLoader(size: 20)
                : const Text('Follow calendar'),
          ),
        ),
      ],
    );
  }
}
