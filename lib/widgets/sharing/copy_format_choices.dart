import 'package:material_ui/material_ui.dart';
import 'package:quark/models/copy_format.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The formats behind **Change** after a download (#5875), one row each with
/// [current] checked.
///
/// Keys: `copy_format_<format>`, such as `copy_format_pdf`.
class CopyFormatChoices extends StatelessWidget {
  const CopyFormatChoices({
    required this.formats,
    required this.current,
    required this.onPicked,
    super.key,
  });

  /// The rows, in order.
  final List<CopyFormat> formats;

  /// The format the last copy was saved in.
  final CopyFormat current;

  /// Called with the row the user taps, [current] included.
  final ValueChanged<CopyFormat> onPicked;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final format in formats)
        ListTile(
          key: ValueKey('copy_format_${format.name}'),
          contentPadding: EdgeInsets.zero,
          title: Text(format.choiceLabel),
          selected: format == current,
          trailing: format == current
              ? Icon(QuarkIcons.check, color: QuarkTokens.of(context).primary)
              : null,
          onTap: () => onPicked(format),
        ),
    ],
  );
}
