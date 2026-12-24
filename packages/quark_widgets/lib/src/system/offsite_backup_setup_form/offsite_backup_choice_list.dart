import 'package:material_ui/material_ui.dart';

/// One question of `OffsiteBackupSetupForm` with one answer: a heading and a
/// radio row per choice, each with a title and a line saying what it means.
///
/// Key prefix: `<keyPrefix>_<choice name>` on each row.
class OffsiteBackupChoiceList<T extends Enum> extends StatelessWidget {
  /// Creates the list. [titles] and [details] have an entry for each of
  /// [choices].
  const OffsiteBackupChoiceList({
    required this.heading,
    required this.choices,
    required this.selected,
    required this.titles,
    required this.details,
    required this.keyPrefix,
    required this.onSelected,
    super.key,
  });

  /// The question, above the rows.
  final String heading;

  /// The answers, in the order drawn.
  final List<T> choices;

  /// The answer chosen now.
  final T selected;

  /// Each answer's name.
  final Map<T, String> titles;

  /// What each answer means, under its name.
  final Map<T, String> details;

  /// The prefix of each row's key.
  final String keyPrefix;

  /// Called with the answer tapped. Null disables the rows.
  final ValueChanged<T>? onSelected;

  @override
  Widget build(BuildContext context) {
    final onSelected = this.onSelected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(heading, style: Theme.of(context).textTheme.titleSmall),
        RadioGroup<T>(
          groupValue: selected,
          onChanged: (value) {
            if (value != null && onSelected != null) onSelected(value);
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final choice in choices)
                RadioListTile<T>(
                  key: ValueKey('${keyPrefix}_${choice.name}'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  enabled: onSelected != null,
                  value: choice,
                  title: Text(titles[choice] ?? choice.name),
                  subtitle: Text(details[choice] ?? ''),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
