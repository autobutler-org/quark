import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One option of a [PhotoExportChoices] row.
@immutable
class PhotoExportChoice<T> {
  /// Creates an option for [value], read as [label].
  const PhotoExportChoice({
    required this.value,
    required this.label,
    required this.keyName,
    this.disabledReason,
  });

  /// The value picking the option chooses.
  final T value;

  /// What the chip reads.
  final String label;

  /// The option's key, `ValueKey(keyName)`.
  final String keyName;

  /// Why the option cannot be picked, its tooltip; null when it can be.
  final String? disabledReason;
}

/// A wrapping row of chips, one per choice, with [selected] picked. A
/// choice with a disabled reason is shown but cannot be picked.
class PhotoExportChoices<T> extends StatelessWidget {
  /// Creates the row.
  const PhotoExportChoices({
    required this.choices,
    required this.selected,
    required this.onSelected,
    super.key,
  });

  /// The options, in order.
  final List<PhotoExportChoice<T>> choices;

  /// The value picked now, or null for none.
  final T? selected;

  /// Called with the value of the chip tapped.
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    ChoiceChip chip(PhotoExportChoice<T> choice) => ChoiceChip(
      mouseCursor: WidgetStateMouseCursor.clickable,
      key: ValueKey(choice.keyName),
      label: Text(choice.label),
      selected: choice.value == selected,
      showCheckmark: false,
      onSelected: choice.disabledReason == null
          ? (_) => onSelected(choice.value)
          : null,
    );
    return Wrap(
      spacing: tokens.spacingSm,
      runSpacing: tokens.spacingSm,
      children: [
        for (final choice in choices)
          if (choice.disabledReason case final reason?)
            Tooltip(message: reason, child: chip(choice))
          else
            chip(choice),
      ],
    );
  }
}
