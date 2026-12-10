import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Holds the rules [CollectionRulesForm] hands back, the way a dialog would,
/// adds a made-up folder when "Add folder" is tapped, and offers [tags] to
/// the tag rule.
class CollectionRulesFormDemo extends StatefulWidget {
  /// Creates the demo starting from [initial], reporting through [log].
  const CollectionRulesFormDemo({
    required this.initial,
    required this.log,
    this.error,
    this.tags = const [],
    super.key,
  });

  /// The rules the form starts with.
  final CollectionRulesValue initial;

  /// The gallery's event logger.
  final void Function(String event) log;

  /// Passed through to [CollectionRulesForm.error].
  final String? error;

  /// Passed through to [CollectionRulesForm.tags].
  final List<PhotoTagItem> tags;

  @override
  State<CollectionRulesFormDemo> createState() =>
      _CollectionRulesFormDemoState();
}

class _CollectionRulesFormDemoState extends State<CollectionRulesFormDemo> {
  late CollectionRulesValue _rules = widget.initial;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: CollectionRulesForm(
        value: _rules,
        error: widget.error,
        tags: widget.tags,
        onChanged: (next) {
          widget.log('CollectionRulesForm.onChanged');
          setState(() => _rules = next);
        },
        onAddFolder: () {
          widget.log('CollectionRulesForm.onAddFolder');
          setState(
            () => _rules = _rules.copyWith(
              folders: [
                ..._rules.folders,
                CollectionFolder(
                  serial: '',
                  path: 'DCIM/Folder ${_rules.folders.length + 1}',
                  label: 'DCIM/Folder ${_rules.folders.length + 1}',
                  driveName: 'Internal storage',
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
