import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// Who picked what on an event's `QuarkPollCard`: one line for each of
/// [options] somebody picked, such as "Coming: ada, bob".
///
/// Key prefix: `poll_plan_names_<id>_<index>`.
class PollPlanNames extends StatelessWidget {
  /// Creates the lines for poll [id].
  const PollPlanNames({
    required this.id,
    required this.options,
    required this.names,
    super.key,
  });

  /// The poll message's id, which the keys carry.
  final String id;

  /// The poll's options, in order.
  final List<String> options;

  /// Who picked each of [options], index for index.
  final List<List<String>> names;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (index, option) in options.indexed)
          if (index < names.length && names[index].isNotEmpty)
            Text(
              '$option: ${names[index].join(', ')}',
              key: ValueKey('poll_plan_names_${id}_$index'),
              style: TextStyle(color: tokens.secondaryForeground, fontSize: 13),
            ),
      ],
    );
  }
}
